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
function Read-InstalledPorts {
    $config = Join-Path $DataRoot 'config'
    $path = Join-Path $config 'application.env'
    foreach ($item in @($DataRoot,$config,$path)) { Assert-NotLink $item }
    $info = Get-Item -LiteralPath $path
    if ($info.PSIsContainer -or $info.Length -gt 32768) { throw 'Invalid protected application environment.' }
    $lines = @(Get-Content -LiteralPath $path)
    $app = @($lines | Where-Object { $_ -cmatch '^PORT=' })
    $origin = @($lines | Where-Object { $_ -cmatch '^APP_ORIGIN=' })
    $db = @($lines | Where-Object { $_ -cmatch '^DATABASE_URL=' })
    if ($app.Count -ne 1 -or $origin.Count -ne 1 -or $db.Count -ne 1 -or
        $app[0] -cnotmatch '^PORT=(30[0-9]{2})$') { throw 'Invalid protected application port.' }
    $appValue = [int]$Matches[1]
    if ($origin[0] -cne ('APP_ORIGIN=http://localhost:' + $appValue) -or
        $db[0] -cnotmatch '^DATABASE_URL=postgresql://nusariksa_app:[a-f0-9]{64}@127\.0\.0\.1:([0-9]{5})/nusariksa$') { throw 'Invalid protected connection.' }
    $dbValue = [int]$Matches[1]
    if ($dbValue -lt 55432 -or $dbValue -gt 55531) { throw 'Invalid protected database port.' }
    $script:AppPort = $appValue
    $script:DbPort = $dbValue
}
function Test-LocalPortAvailable([int]$Port) {
    if (@(Get-NetTCPConnection -State Listen -LocalPort $Port -ErrorAction SilentlyContinue).Count) { return $false }
    $listener = New-Object Net.Sockets.TcpListener([Net.IPAddress]::Loopback,$Port)
    try { $listener.ExclusiveAddressUse = $true; $listener.Start(); return $true }
    catch { return $false }
    finally { $listener.Stop() }
}
function Find-LocalPort([int]$First,[int]$Last) {
    for ($candidate=$First; $candidate -le $Last; $candidate++) {
        if (Test-LocalPortAvailable $candidate) { return $candidate }
    }
    throw 'Tidak ada port lokal yang tersedia dalam rentang instalasi.'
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


# Retained data identity for explicit local reinstall. Not a signature;
# administrators and the protected volume remain trusted.
function Get-RetainedDataIdentity([string]$Mode,[switch]$AllowIncomplete) {
    if ($Mode -cnotin @('server','standalone')) { throw 'Invalid retained mode.' }
    Assert-NotLink $DataRoot
    $admin = Join-Path $DataRoot 'admin'
    Assert-NotLink $admin
    foreach ($rule in (Get-Acl -LiteralPath $admin).GetAccessRules($true,$true,[Security.Principal.SecurityIdentifier])) {
        if ($rule.AccessControlType -eq 'Allow' -and $rule.IdentityReference.Value -notin @('S-1-5-18','S-1-5-32-544')) { throw 'Unexpected retained admin ACL.' }
    }
    foreach ($dir in @('database','config','logs')) { Assert-NotLink (Join-Path $DataRoot $dir) }
    foreach ($name in @('admin\active-restore-pending','config\server-change-pending','database\postmaster.pid')) {
        if (Test-Path -LiteralPath (Join-Path $DataRoot $name)) { throw 'Pending transaction or database active.' }
    }
    $status = Join-Path $DataRoot 'installation-status.txt'
    Assert-NotLink $status
    $history = @(Get-Content -LiteralPath $status)
    if (-not ($history -ccontains 'complete')) {
        if (-not $AllowIncomplete) { throw 'Original installation incomplete.' }
        # Only the fully provisioned, detached startup-failure path is
        # eligible. An early or ambiguous failure needs manual recovery.
        $expected = @('acl-secured','initdb','configure-database','register-database-service','start-database-service','provision-database')
        if ($history.Count -lt 12 -or ($history[0..5] -join '|') -cne ($expected -join '|') -or
            $history[6] -cnotmatch '^\{"status":"PASS","postgresMajor":17,"migrations":[1-9][0-9]*\}$' -or
            ($history[7..10] -join '|') -cne 'configure-application|register-application-service|start-application-service|application-readiness' -or
            $history[11] -cnotmatch '^FAILED application-readiness [A-Za-z0-9]+$') { throw 'Installation is not eligible for automatic repair.' }
    } elseif ($AllowIncomplete) {
        throw 'Completed installation is not eligible for failed-install repair.'
    }
    $hashes = [ordered]@{}
    foreach ($name in @('admin\provision.env','config\application.env','config\server.json','database\PG_VERSION','database\postgresql.conf','database\postgresql.auto.conf','database\pg_hba.conf')) {
        $path = Join-Path $DataRoot $name
        Assert-NotLink $path
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw 'Retained file missing.' }
        $hashes[$name] = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLowerInvariant()
    }
    if ((Get-Content -LiteralPath (Join-Path $DataRoot 'database\PG_VERSION') -Raw).Trim() -cne '17') { throw 'Unsupported PostgreSQL major.' }
    $transport = Get-Content -LiteralPath (Join-Path $DataRoot 'config\server.json') -Raw | ConvertFrom-Json
    if ($transport.mode -cne 'local' -or @($transport.PSObject.Properties.Name).Count -ne 1) { throw 'Reattach requires local transport.' }
    $tablespaces = Join-Path $DataRoot 'database\pg_tblspc'
    Assert-NotLink $tablespaces
    if (@(Get-ChildItem -LiteralPath $tablespaces -Force).Count) { throw 'External tablespaces not supported.' }
    return ([ordered]@{version=1;mode=$Mode;hashes=$hashes} | ConvertTo-Json -Depth 4 -Compress)
}
function Write-RetainedDataIdentity([string]$Mode,[switch]$AllowIncomplete) {
    $identity = Get-RetainedDataIdentity $Mode -AllowIncomplete:$AllowIncomplete
    $target = Join-Path $DataRoot 'admin\retained-installation.json'
    if (Test-Path -LiteralPath $target) { throw 'Retained marker already exists.' }
    $temp = Join-Path $DataRoot ('admin\retained-' + [Guid]::NewGuid().ToString('N') + '.tmp')
    $stream = [IO.File]::Open($temp,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
    try {
        $bytes = [Text.Encoding]::UTF8.GetBytes($identity)
        $stream.Write($bytes,0,$bytes.Length)
        $stream.Flush($true)
    } finally { $stream.Dispose() }
    [IO.File]::Move($temp,$target)
}
function Assert-RetainedDataIdentity([string]$Mode,[switch]$AllowIncomplete) {
    $identity = Get-RetainedDataIdentity $Mode -AllowIncomplete:$AllowIncomplete
    $target = Join-Path $DataRoot 'admin\retained-installation.json'
    Assert-NotLink $target
    if ((Get-Item -LiteralPath $target).Length -gt 4096 -or (Get-Content -LiteralPath $target -Raw) -cne $identity) { throw 'Retained identity mismatch.' }
}
