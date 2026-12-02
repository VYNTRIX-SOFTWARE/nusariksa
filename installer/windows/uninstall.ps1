. (Join-Path $PSScriptRoot 'common.ps1')
. (Join-Path $PSScriptRoot 'server-firewall.ps1')
Assert-Admin
Assert-NotLink $AppRoot
$config = Join-Path $DataRoot 'config'
$lock = $null
try {
    if (Test-Path -LiteralPath $config) {
        Assert-NotLink $DataRoot
        $lock = Open-ServerConfigurationLock $config
    }
    # Verify ownership before modifying anything; never delete a colliding rule.
    $null = Assert-OwnedService $AppService $Wrapper
    $null = Assert-OwnedService $DbService (Join-Path $PgBin 'pg_ctl.exe')
    $null = Get-OwnedRule
    Remove-OwnedService $AppService $Wrapper
    Remove-OwnedRule
    Remove-OwnedService $DbService (Join-Path $PgBin 'pg_ctl.exe')
} finally {
    if ($lock) { $lock.Dispose() }
}
# Database, configuration, logs, certificates and encryption keys are deliberately not removed.
