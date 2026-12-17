param([Parameter(Mandatory=$true)][ValidateSet('standalone','server')][string]$Mode)
. (Join-Path $PSScriptRoot 'common.ps1')
. (Join-Path $PSScriptRoot 'server-firewall.ps1')
Assert-Admin
# Executed from the new setup's private temporary directory, before any
# installed files are replaced. Do not run the old installation's scripts.
if (Get-Service $DbService,$AppService -ErrorAction SilentlyContinue) { throw 'Repair requires detached services.' }
Assert-RuleScope ([pscustomobject]@{mode='local'})
Assert-NotLink $DataRoot
Assert-NotLink $AppRoot
$modePath = Join-Path $AppRoot 'installation-mode.txt'
Assert-NotLink $modePath
if ((Get-Content -LiteralPath $modePath -Raw) -cne $Mode) { throw 'Repair mode mismatch.' }
$registry = 'HKLM:\Software\VYNTRIX\NusaRiksa'
if (Test-Path -LiteralPath $registry) {
    $value = Get-ItemProperty -LiteralPath $registry -Name InstallMode -ErrorAction SilentlyContinue
    if ($value -and $value.InstallMode -cne $Mode) { throw 'Registry mode mismatch.' }
}
# Require protected ACL on all retained configuration and database paths.
# Walk manually: do not traverse junctions or symbolic links.
$trusted = @('S-1-5-18','S-1-5-32-544')
foreach ($service in @($DbService,$AppService)) {
    # Service SID is deterministic even after SCM removes the service.
    $sha = [Security.Cryptography.SHA1]::Create()
    try { $hash = $sha.ComputeHash([Text.Encoding]::Unicode.GetBytes($service.ToUpperInvariant())) } finally { $sha.Dispose() }
    $parts = @(0,4,8,12,16 | ForEach-Object { [BitConverter]::ToUInt32($hash,$_) })
    $trusted += ('S-1-5-80-' + ($parts -join '-'))
}
function Assert-ProtectedItem([string]$Path) {
    Assert-NotLink $Path
    $acl = Get-Acl -LiteralPath $Path
    foreach ($rule in $acl.GetAccessRules($true,$true,[Security.Principal.SecurityIdentifier])) {
        if ($rule.AccessControlType -eq 'Allow' -and $rule.IdentityReference.Value -notin $trusted) {
            throw 'Unexpected retained data access policy.'
        }
    }
}
$pending = New-Object 'System.Collections.Generic.Stack[string]'
$pending.Push($DataRoot)
while ($pending.Count) {
    $path = $pending.Pop()
    Assert-ProtectedItem $path
    if (Test-Path -LiteralPath $path -PathType Container) {
        foreach ($child in Get-ChildItem -LiteralPath $path -Force) { $pending.Push($child.FullName) }
    }
}
$lock = Open-ServerConfigurationLock (Join-Path $DataRoot 'config')
try {
    $marker = Join-Path $DataRoot 'admin\retained-installation.json'
    if (Test-Path -LiteralPath $marker) {
        Assert-RetainedDataIdentity $Mode -AllowIncomplete
    } else {
        Write-RetainedDataIdentity $Mode -AllowIncomplete
    }
    # Keep the previous binaries intact, but never load code or dependencies
    # from them when installing the new package.
    $archive = $AppRoot + '-repair-' + [Guid]::NewGuid().ToString('N')
    if (Test-Path -LiteralPath $archive) { throw 'Repair archive collision.' }
    [IO.Directory]::Move($AppRoot,$archive)
    Write-Output 'PASS: repair preflight preserved existing data and archived prior program files.'
} finally { $lock.Dispose() }
