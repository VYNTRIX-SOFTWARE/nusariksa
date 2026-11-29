. (Join-Path $PSScriptRoot 'common.ps1')
Assert-Admin
Assert-NotLink $AppRoot
Remove-OwnedService $AppService $Wrapper
Remove-OwnedService $DbService (Join-Path $PgBin 'pg_ctl.exe')
# Database, logs and encryption keys are deliberately not removed.
