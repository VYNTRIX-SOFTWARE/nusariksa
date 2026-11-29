. (Join-Path $PSScriptRoot 'common.ps1')
Assert-Admin
$exe = Join-Path (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path 'dist\NusaRiksa-Setup-x64-evaluation.exe'
$prior = @(Get-Service | Where-Object { $_.Name -like '*postgres*' } | Select-Object Name,Status)
if (Test-Path -LiteralPath $DataRoot) { throw 'Smoke test requires a disposable host.' }
$setupLog = Join-Path ([IO.Path]::GetTempPath()) ('nr-setup-' + [Guid]::NewGuid().ToString('N') + '.log')
try {
    $p = Start-Process -FilePath $exe -ArgumentList ('/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /LOG="' + $setupLog + '"') -Wait -PassThru
    Write-Output "Setup exit code: $($p.ExitCode)"
    if ($p.ExitCode -ne 0) { throw 'Installer exit code indicates failure.' }
    $journal = Join-Path $DataRoot 'installation-status.txt'
    if (-not (Test-Path -LiteralPath $journal) -or (Get-Content -LiteralPath $journal -Tail 1) -ne 'complete') { throw 'Provisioning did not complete.' }
    foreach ($name in @($DbService,$AppService)) {
        if ((Get-Service -Name $name -ErrorAction Stop).Status -ne 'Running') { throw 'Service not running after setup.' }
    }
    Wait-Ready
} catch {
    if (Test-Path -LiteralPath $setupLog) {
        Get-Content -LiteralPath $setupLog | Where-Object { $_ -match 'NusaRiksa script (install.ps1 exit code: [0-9]+|could not start: install.ps1)' }
    }
    $journal = Join-Path $DataRoot 'installation-status.txt'
    if (Test-Path -LiteralPath $journal) {
        Get-Content -LiteralPath $journal | Where-Object { $_ -match '^(acl-secured|initdb|configure-database|register-database-service|start-database-service|provision-database|configure-application|register-application-service|start-application-service|application-readiness|complete|FAILED [a-z-]+ [A-Za-z0-9]+)$' -or $_ -match '^\{"status":"FAIL","stage":"[a-z-]+","code":"[A-Z0-9]+"\}$' }
    }
    Get-Service -Name $DbService,$AppService -ErrorAction SilentlyContinue | Select-Object Name,Status | Format-Table | Out-String | Write-Output
    throw
} finally {
    if (Test-Path -LiteralPath $setupLog) { Remove-Item -LiteralPath $setupLog -Force }
}
foreach ($name in @($DbService,$AppService)) {
    if ((Get-Service $name).Status -ne 'Running') { throw 'Service not running.' }
    $svc = Get-CimInstance Win32_Service -Filter "Name='$name'"
    if ($svc.StartName -ne ("NT SERVICE\" + $name) -or $svc.StartMode -ne 'Auto') { throw 'Unexpected service identity or startup mode.' }
}
foreach ($port in @($AppPort,$DbPort)) {
    $listeners = @(Get-NetTCPConnection -State Listen -LocalPort $port)
    if ($listeners.Count -lt 1 -or @($listeners | Where-Object LocalAddress -ne '127.0.0.1').Count -gt 0) { throw 'Unexpected listener.' }
}
$keys = Join-Path $DataRoot 'config\application.env'
$before = (Get-FileHash -LiteralPath $keys).Hash
Restart-Service -Name $AppService
Wait-Ready
if ((Get-FileHash -LiteralPath $keys).Hash -ne $before) { throw 'Config changed after restart.' }
$p = Start-Process -FilePath (Join-Path $AppRoot 'unins000.exe') -ArgumentList '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART' -Wait -PassThru
if ($p.ExitCode -ne 0) { throw 'Uninstall failed.' }
if (Get-Service $AppService,$DbService -ErrorAction SilentlyContinue) { throw 'Services remain.' }
if (-not (Test-Path -LiteralPath (Join-Path $DataRoot 'database\PG_VERSION')) -or (Get-FileHash -LiteralPath $keys).Hash -ne $before) { throw 'Data or keys lost.' }
foreach ($old in $prior) {
    if ((Get-Service -Name $old.Name).Status -ne $old.Status) { throw 'Existing PostgreSQL service changed.' }
}
Write-Output 'PASS: install, readiness, service identity, loopback, restart, uninstall preservation.'
