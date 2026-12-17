# Disposable hosted runner with the full evaluation package already installed.
. (Join-Path $PSScriptRoot 'common.ps1')
Assert-Admin
if ($env:GITHUB_ACTIONS -cne 'true' -or $env:RUNNER_ENVIRONMENT -cne 'github-hosted') { throw 'Hosted update fixture required.' }
$root = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$payload = Join-Path $root 'dist\update-work\upgrade-payload.zip'
$exe = Join-Path $root 'dist\update\NusaRiksa-Update-x64-evaluation.exe'
$script = Join-Path $PSScriptRoot 'update.ps1'
$ps = Join-Path ([Environment]::SystemDirectory) 'WindowsPowerShell\v1.0\powershell.exe'
$hash = (Get-FileHash -LiteralPath $payload).Hash.ToLowerInvariant()
$pending = $AppRoot + '-update-pending'
$marker = Join-Path $AppRoot 'application\ci-previous-version.txt'
$admin = Join-Path $DataRoot 'admin'
$protected = @('config\application.env','config\server.json','admin\provision.env')
$before = @{}
foreach ($name in $protected) { $before[$name] = (Get-FileHash -LiteralPath (Join-Path $DataRoot $name)).Hash }
Read-InstalledPorts
function Assert-DataAndServices {
    foreach ($name in $protected) {
        if ((Get-FileHash -LiteralPath (Join-Path $DataRoot $name)).Hash -cne $before[$name]) { throw 'Update changed protected configuration.' }
    }
    foreach ($name in @($AppService,$DbService)) {
        if ((Get-Service $name).Status -ne 'Running' -or (Get-CimInstance Win32_Service -Filter "Name='$name'").StartMode -ne 'Auto') { throw 'Update did not restore normal service state.' }
    }
    Wait-Ready
}
function Count-VerifiedBackup {
    return @(
        Get-ChildItem -LiteralPath $admin -Directory | Where-Object {
            $_.Name -cmatch '^upgrade-backup-[a-f0-9]{32}$' -and
            (Test-Path -LiteralPath (Join-Path $_.FullName 'complete.txt')) -and
            (Get-Content -LiteralPath (Join-Path $_.FullName 'complete.txt') -Raw) -ceq 'verified'
        }
    ).Count
}
# Expected nonzero exits are isolated in child process objects so the
# surrounding PowerShell workflow does not inherit a stale LASTEXITCODE.
function Invoke-UpdateFailureFixture([string]$SwitchName) {
    if ($SwitchName -cnotin @('-TestFailAfterSwap','-TestInterruptAfterSwap')) { throw 'Invalid fixture switch.' }
    $arguments = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' + $script + '" -Payload "' + $payload + '" -PayloadSha256 ' + $hash + ' ' + $SwitchName
    $child = Start-Process -FilePath $ps -ArgumentList $arguments -Wait -PassThru -NoNewWindow
    try { return $child.ExitCode } finally { $child.Dispose() }
}
$baseline = Count-VerifiedBackup
Write-PrivateText $marker 'old-version-fixture'
$rollbackExit = Invoke-UpdateFailureFixture '-TestFailAfterSwap'
if ($rollbackExit -ne 1 -or (Test-Path -LiteralPath $pending) -or
    (Get-Content -LiteralPath $marker -Raw) -cne 'old-version-fixture' -or (Count-VerifiedBackup) -ne ($baseline+1)) { throw 'Rollback fixture failed.' }
Assert-DataAndServices
Write-Output 'PASS: automatic rollback after replacement preserves previous program, protected config and readiness.'

$interruptExit = Invoke-UpdateFailureFixture '-TestInterruptAfterSwap'
if ($interruptExit -ne 22 -or -not (Test-Path -LiteralPath $pending) -or (Test-Path -LiteralPath $marker) -or (Count-VerifiedBackup) -ne ($baseline+2)) { throw 'Interrupted update fixture failed.' }
foreach ($name in @($AppService,$DbService)) {
    if ((Get-Service $name).Status -ne 'Stopped' -or (Get-CimInstance Win32_Service -Filter "Name='$name'").StartMode -ne 'Disabled') { throw 'Interrupted update exposed services.' }
}
$p = Start-Process -FilePath $exe -ArgumentList '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART' -Wait -PassThru
if ($p.ExitCode -eq 0 -or (Test-Path -LiteralPath $pending) -or (Get-Content -LiteralPath $marker -Raw) -cne 'old-version-fixture') { throw 'Interrupted transaction recovery failed.' }
Assert-DataAndServices
Write-Output 'PASS: updater resolves interrupted replacement and restores previous program.'

$updateLog = Join-Path ([IO.Path]::GetTempPath()) ('nr-update-' + [Guid]::NewGuid().ToString('N') + '.log')
try {
    $p = Start-Process -FilePath $exe -ArgumentList ('/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /LOG="' + $updateLog + '"') -Wait -PassThru
    $stageLog = Get-Content -LiteralPath $updateLog -Raw
    foreach ($stageMarker in @('NR_PROGRESS:update-preflight','NR_PROGRESS:update-backup','NR_PROGRESS:update-swap','NR_PROGRESS:update-verify','NR_PROGRESS:update-finalize')) {
        if (-not $stageLog.Contains($stageMarker)) { throw ('Missing updater progress marker: ' + $stageMarker) }
    }
    Write-Output 'PASS: actual updater receives transaction progress events.'
} finally {
    if (Test-Path -LiteralPath $updateLog) { Remove-Item -LiteralPath $updateLog -Force }
}
if ($p.ExitCode -ne 0 -or (Test-Path -LiteralPath $pending) -or (Test-Path -LiteralPath $marker) -or (Count-VerifiedBackup) -ne ($baseline+3)) { throw 'Lightweight executable update failed.' }
Assert-DataAndServices
Write-Output 'PASS: actual lightweight update executable preserves data and restarts services without uninstall.'
