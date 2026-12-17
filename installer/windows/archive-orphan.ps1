. (Join-Path $PSScriptRoot 'common.ps1')
. (Join-Path $PSScriptRoot 'server-firewall.ps1')
Assert-Admin
if ((Test-Path -LiteralPath $AppRoot) -or (Test-Path -LiteralPath 'HKLM:\Software\VYNTRIX\NusaRiksa') -or
    (Get-Service $DbService,$AppService -ErrorAction SilentlyContinue)) { throw 'Program or services still present.' }
Assert-RuleScope ([pscustomobject]@{mode='local'})
Assert-NotLink $DataRoot
if (-not (Test-Path -LiteralPath $DataRoot -PathType Container)) { throw 'No orphan directory.' }
foreach ($name in @('admin\retained-installation.json','admin\active-restore-pending','config\server-change-pending','database\postmaster.pid')) {
    if (Test-Path -LiteralPath (Join-Path $DataRoot $name)) { throw 'Retained identity, active database or maintenance transaction requires separate recovery.' }
}
# Never copy, follow links, loosen ACLs or delete prior data. A same-volume
# rename preserves data and its access policy. Reject unexpected access.
$trusted = @('S-1-5-18','S-1-5-32-544')
foreach ($service in @($DbService,$AppService)) {
    $sha = [Security.Cryptography.SHA1]::Create()
    try { $hash = $sha.ComputeHash([Text.Encoding]::Unicode.GetBytes($service.ToUpperInvariant())) } finally { $sha.Dispose() }
    $parts = @(0,4,8,12,16 | ForEach-Object { [BitConverter]::ToUInt32($hash,$_) })
    $trusted += ('S-1-5-80-' + ($parts -join '-'))
}
$pending = New-Object 'System.Collections.Generic.Stack[string]'
$pending.Push($DataRoot)
while ($pending.Count) {
    $path = $pending.Pop()
    Assert-NotLink $path
    foreach ($rule in (Get-Acl -LiteralPath $path).GetAccessRules($true,$true,[Security.Principal.SecurityIdentifier])) {
        if ($rule.AccessControlType -eq 'Allow' -and $rule.IdentityReference.Value -notin $trusted) { throw 'Unexpected orphan data access policy.' }
    }
    if (Test-Path -LiteralPath $path -PathType Container) {
        foreach ($child in Get-ChildItem -LiteralPath $path -Force) { $pending.Push($child.FullName) }
    }
}
# The directory cannot be renamed while an exclusive configuration handle is held.
# Refuse active maintenance; recheck the service and database markers immediately
# before the move. All operations require administrator privileges.
$config = Join-Path $DataRoot 'config'
if (Test-Path -LiteralPath $config) {
    $lock = Open-ServerConfigurationLock $config
    $lock.Dispose()
}
if ((Get-Service $DbService,$AppService -ErrorAction SilentlyContinue) -or
    (Test-Path -LiteralPath (Join-Path $DataRoot 'database\postmaster.pid'))) { throw 'Data became active.' }
$archive = $DataRoot + '-arsip-' + (Get-Date -Format 'yyyyMMdd-HHmmss') + '-' + [Guid]::NewGuid().ToString('N')
[IO.Directory]::Move($DataRoot,$archive)
Write-Output 'PASS: orphan data archived without deletion.'
