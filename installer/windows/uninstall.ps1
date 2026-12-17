. (Join-Path $PSScriptRoot 'common.ps1')
. (Join-Path $PSScriptRoot 'server-firewall.ps1')
Assert-Admin
Assert-NotLink $AppRoot
# WinSW's XML is generated at install time, not tracked by Inno Setup.
# Only remove that exact program-side file after verifying service ownership.
$wrapperDirectory = Split-Path -Parent $Wrapper
Assert-NotLink $wrapperDirectory
$wrapperConfig = [IO.Path]::ChangeExtension($Wrapper,'.xml')
if (Test-Path -LiteralPath $wrapperConfig) {
    Assert-NotLink $wrapperConfig
    if (-not (Test-Path -LiteralPath $wrapperConfig -PathType Leaf)) { throw 'Unexpected service configuration path.' }
}
$config = Join-Path $DataRoot 'config'
$lock = $null
try {
    if (Test-Path -LiteralPath $config) {
        Assert-NotLink $DataRoot
        $lock = Open-ServerConfigurationLock $config
    }
    if ((Test-Path -LiteralPath (Join-Path $DataRoot 'admin\active-restore-pending')) -or (Test-Path -LiteralPath (Join-Path $config 'server-change-pending'))) { throw 'Pending maintenance transaction.' }
    if (Test-Path -LiteralPath ($AppRoot + '-update-pending')) { throw 'Update recovery pending; rerun updater.' }
    # Verify ownership before modifying anything; never delete a colliding rule.
    $ownsApp = Assert-OwnedService $AppService $Wrapper
    $ownsDb = Assert-OwnedService $DbService (Join-Path $PgBin 'pg_ctl.exe')
    $null = Get-OwnedRule
    $retain = $false
    if ($ownsApp -and $ownsDb -and (Test-Path -LiteralPath (Join-Path $config 'server.json'))) {
        $transport = Get-Content -LiteralPath (Join-Path $config 'server.json') -Raw | ConvertFrom-Json
        $retain = $transport.mode -ceq 'local'
    }
    Remove-OwnedService $AppService $Wrapper
    Remove-OwnedRule
    Remove-OwnedService $DbService (Join-Path $PgBin 'pg_ctl.exe')
    # A successful sc delete can mark a service for deletion before it disappears.
    # Do not remove its generated configuration until the service is gone.
    for ($attempt = 0; $attempt -lt 30; $attempt++) {
        if (-not (Get-Service -Name $AppService,$DbService -ErrorAction SilentlyContinue)) { break }
        Start-Sleep -Seconds 1
    }
    if (Get-Service -Name $AppService,$DbService -ErrorAction SilentlyContinue) { throw 'Services still present after removal.' }
    if ($retain) {
        $modePath = Join-Path $AppRoot 'installation-mode.txt'
        Assert-NotLink $modePath
        Write-RetainedDataIdentity (Get-Content -LiteralPath $modePath -Raw)
    }
    if (Test-Path -LiteralPath $wrapperConfig) {
        Assert-NotLink $wrapperConfig
        if (-not (Test-Path -LiteralPath $wrapperConfig -PathType Leaf)) { throw 'Unexpected service configuration path.' }
        Remove-Item -LiteralPath $wrapperConfig -Force
        if (Test-Path -LiteralPath $wrapperConfig) { throw 'Generated service configuration remains.' }
    }
    $portMarker = Join-Path $AppRoot 'local-port.txt'
    if (Test-Path -LiteralPath $portMarker) {
        Assert-NotLink $portMarker
        if (-not (Test-Path -LiteralPath $portMarker -PathType Leaf)) { throw 'Unexpected desktop port marker.' }
        Remove-Item -LiteralPath $portMarker -Force
    }
} finally {
    if ($lock) { $lock.Dispose() }
}
# Database, configuration, logs, certificates and encryption keys are deliberately not removed.
