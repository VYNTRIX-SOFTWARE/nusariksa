Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$AppRoot = Join-Path ([Environment]::GetFolderPath('ProgramFiles')) 'NusaRiksa'
$DataRoot = Join-Path ([Environment]::GetFolderPath('CommonApplicationData')) 'NusaRiksa'
$DbService = 'NusaRiksa-Database'
$AppService = 'NusaRiksa-Application'
$DbPort = 55432
$AppPort = 3000
$PgBin = Join-Path $AppRoot 'postgresql\bin'
$Node = Join-Path $AppRoot 'runtime\node.exe'
$Application = Join-Path $AppRoot 'application'
$Wrapper = Join-Path $AppRoot 'services\NusaRiksa-Application.exe'
function Invoke-Checked([string]$Executable, [string[]]$Arguments) {
    & $Executable @Arguments
    if ($LASTEXITCODE -ne 0) { throw "Command failed: $([IO.Path]::GetFileName($Executable))" }
}
function Assert-Admin {
    $p = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
    if (-not $p.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { throw 'Administrator Windows diperlukan.' }
}
function Assert-NotLink([string]$Path) {
    if ((Get-Item -LiteralPath $Path -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Reparse point tidak diizinkan.' }
}
function Write-PrivateText([string]$Path,[string]$Value) {
    [IO.File]::WriteAllText($Path,$Value,(New-Object Text.UTF8Encoding($false)))
}
function New-Random([int]$Count,[switch]$Base64) {
    $bytes = New-Object byte[] $Count
    $rng = [Security.Cryptography.RandomNumberGenerator]::Create()
    try { $rng.GetBytes($bytes) } finally { $rng.Dispose() }
    if ($Base64) { return [Convert]::ToBase64String($bytes) }
    return [BitConverter]::ToString($bytes).Replace('-','').ToLowerInvariant()
}
function Grant-Path([string]$Path,[string]$Identity,[string]$Rights) {
    Invoke-Checked 'icacls.exe' @($Path,'/grant:r',($Identity + ':' + $Rights)) | Out-Null
}
function Assert-OwnedService([string]$Name,[string]$Executable) {
    $svc = Get-Service -Name $Name -ErrorAction SilentlyContinue
    if (-not $svc) { return $false }
    $image = (Get-ItemProperty -LiteralPath ('HKLM:\SYSTEM\CurrentControlSet\Services\' + $Name)).ImagePath
    if (-not ($image -eq $Executable -or $image -eq ('"' + $Executable + '"') -or $image.StartsWith(('"' + $Executable + '" '),[StringComparison]::OrdinalIgnoreCase))) {
        throw 'Layanan dengan nama yang sama bukan milik instalasi ini.'
    }
    return $true
}
function Remove-OwnedService([string]$Name,[string]$Executable) {
    if (Assert-OwnedService $Name $Executable) {
        $svc = Get-Service -Name $Name
        if ($svc.Status -ne 'Stopped') {
            Stop-Service -Name $Name -ErrorAction Stop
            $svc.WaitForStatus('Stopped',[TimeSpan]::FromSeconds(40))
        }
        Invoke-Checked 'sc.exe' @('delete',$Name) | Out-Null
    }
}
function Wait-Ready {
    $last = 'no-response'
    for ($i = 0; $i -lt 60; $i++) {
        try {
            $req = [Net.HttpWebRequest]::Create("http://127.0.0.1:$AppPort/ready")
            $req.Proxy = $null
            $req.Timeout = 2000
            $req.ReadWriteTimeout = 2000
            $res = $req.GetResponse()
            try {
                $last = [int]$res.StatusCode
                if ($last -eq 200) { return }
            } finally { $res.Dispose() }
        } catch [Net.WebException] {
            if ($_.Exception.Response) {
                $last = [int]$_.Exception.Response.StatusCode
                $_.Exception.Response.Dispose()
            } else { $last = $_.Exception.Status.ToString() }
        }
        Start-Sleep -Seconds 1
    }
    throw ('Aplikasi belum siap. Readiness: ' + $last)
}

# PowerShell 5.1 coerces a plain $null to an empty .NET string.
# Preserve a genuine null backup argument; the transaction has its own backup.
function Replace-ConfigurationFile([string]$Source,[string]$Destination) {
    Assert-NotLink $Source
    Assert-NotLink $Destination
    if ([IO.Path]::GetDirectoryName($Source) -ine [IO.Path]::GetDirectoryName($Destination)) {
        throw 'Configuration replacement requires the same directory.'
    }
    $originalAcl = Get-Acl -LiteralPath $Destination
    $expectedPolicy = Get-ConfigurationFileAccessPolicy $Destination
    # Both paths are inside the same protected directory. Copy the target's
    # access policy before replacement and explicitly restore it afterward.
    Set-Acl -LiteralPath $Source -AclObject $originalAcl
    [IO.File]::Replace($Source,$Destination,[System.Management.Automation.Language.NullString]::Value)
    Set-Acl -LiteralPath $Destination -AclObject $originalAcl
    if ((Get-ConfigurationFileAccessPolicy $Destination) -cne $expectedPolicy) {
        throw 'Configuration replacement changed file access policy.'
    }
}

# Compare owner, group, inheritance protection and ordered effective DACL ACEs.
# SDDL serialization may differ in automatic-inheritance metadata without
# changing these security properties.
function Get-ConfigurationFileAccessPolicy([string]$Path) {
    $acl = Get-Acl -LiteralPath $Path
    $sidType = [Security.Principal.SecurityIdentifier]
    $rules = @($acl.GetAccessRules($true,$true,$sidType) | ForEach-Object {
        [ordered]@{sid=$_.IdentityReference.Value; rights=[int]$_.FileSystemRights;
            type=[int]$_.AccessControlType; inheritance=[int]$_.InheritanceFlags;
            propagation=[int]$_.PropagationFlags; inherited=$_.IsInherited}
    })
    return ([ordered]@{owner=$acl.GetOwner($sidType).Value; group=$acl.GetGroup($sidType).Value;
        protected=$acl.AreAccessRulesProtected; canonical=$acl.AreAccessRulesCanonical; rules=$rules} | ConvertTo-Json -Depth 5 -Compress)
}

