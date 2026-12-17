. (Join-Path $PSScriptRoot 'common.ps1')
Assert-Admin
if ($env:GITHUB_ACTIONS -ne 'true') { throw 'Installation mode smoke requires a disposable CI host.' }
$exe = Join-Path (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path 'dist\NusaRiksa-Setup-x64-evaluation.exe'
$registry = 'HKLM:\Software\VYNTRIX\NusaRiksa'
$baseArgs = '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART'
function Invoke-Setup([string]$ModeArgs,[bool]$ExpectSuccess) {
    $p = Start-Process -FilePath $exe -ArgumentList ($baseArgs + ' ' + $ModeArgs) -Wait -PassThru
    if (($p.ExitCode -eq 0) -ne $ExpectSuccess) { throw "Unexpected setup exit code: $($p.ExitCode) for $ModeArgs" }
    if ($ExpectSuccess -and (Test-Path -LiteralPath (Join-Path $DataRoot 'config\application.env'))) { Read-InstalledPorts }
}
function Assert-Mode([string]$Mode) {
    if ((Get-Content -LiteralPath (Join-Path $AppRoot 'installation-mode.txt') -Raw) -cne $Mode) { throw 'Incorrect mode marker.' }
    if ((Get-ItemProperty -LiteralPath $registry).InstallMode -cne $Mode) { throw 'Incorrect registry mode.' }
}
function Assert-NoServer {
    if (Test-Path -LiteralPath (Join-Path $AppRoot 'NusaRiksaManager.exe')) { throw 'Client contains Manager.' }
    foreach ($dir in @('runtime','postgresql','application','services','tools')) {
        if (Test-Path -LiteralPath (Join-Path $AppRoot $dir)) { throw "Client contains server component: $dir" }
    }
    if ((Test-Path -LiteralPath $DataRoot) -or (Get-Service $DbService,$AppService -ErrorAction SilentlyContinue)) { throw 'Unexpected server footprint.' }
    if (Get-NetFirewallRule -Name 'NusaRiksa-LAN-HTTPS' -ErrorAction SilentlyContinue) { throw 'Unexpected firewall rule.' }
}
function Invoke-Uninstall {
    $p = Start-Process -FilePath (Join-Path $AppRoot 'unins000.exe') -ArgumentList $baseArgs -Wait -PassThru
    if ($p.ExitCode -ne 0) { throw 'Uninstall failed.' }
    # Inno may finish removing its own executable via a temporary process.
    # Keep the strict directory assertion, with a bounded wait and diagnostics.
    for ($attempt = 0; $attempt -lt 30 -and (Test-Path -LiteralPath $AppRoot); $attempt++) {
        Start-Sleep -Seconds 1
    }
    if (Test-Path -LiteralPath $AppRoot) {
        Assert-NotLink $AppRoot
        # Only report relative names; never read contents or log credentials.
        Get-ChildItem -LiteralPath $AppRoot -Force -Recurse |
            Select-Object -First 40 |
            ForEach-Object { Write-Output ('Remaining program entry: ' + $_.FullName.Substring($AppRoot.Length + 1)) }
        throw 'Program directory remains.'
    }
    if (Test-Path -LiteralPath $registry) {
        if ((Get-Item -LiteralPath $registry).GetValueNames() -contains 'InstallMode') { throw 'Installation mode registry remains.' }
    }
}
if ((Test-Path -LiteralPath $AppRoot) -or (Test-Path -LiteralPath $DataRoot) -or
    (Get-Service $DbService,$AppService -ErrorAction SilentlyContinue) -or
    (Get-NetFirewallRule -Name 'NusaRiksa-LAN-HTTPS' -ErrorAction SilentlyContinue)) { throw 'Host is not disposable.' }
Invoke-Setup '/MODE=invalid' $false
Invoke-Setup '/MODE=client' $false
Invoke-Setup '/MODE=client /SERVERURL=http://server.example.test' $false
Invoke-Setup '/MODE=client /SERVERURL=https://user@server.example.test' $false
Invoke-Setup '/MODE=client /SERVERURL=https://server.example.test:8443' $true
if ((Get-Content -LiteralPath (Join-Path $AppRoot 'client-origin.txt') -Raw) -cne 'https://server.example.test:8443') { throw 'Client origin default missing or changed.' }
Assert-Mode 'client'
Assert-NoServer
if (-not (Test-Path -LiteralPath (Join-Path $AppRoot 'NusaRiksa.exe') -PathType Leaf)) { throw 'Client desktop missing.' }
$built = Join-Path (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path 'desktop\target\x86_64-pc-windows-msvc\release\NusaRiksa.exe'
if ((Get-FileHash -LiteralPath $built).Hash -ne (Get-FileHash -LiteralPath (Join-Path $AppRoot 'NusaRiksa.exe')).Hash) { throw 'Client desktop differs from build.' }
Invoke-Setup '/MODE=server' $false
Assert-Mode 'client'
Assert-NoServer
Invoke-Uninstall
Assert-NoServer
Write-Output 'PASS: client address validation, persistent HTTPS installation default, mode collision and uninstall.'
# Synthetic orphan path matching uninstall after a failed provisioning attempt.
# Test on hosted disposable runner only; preserve the fixture byte for byte.
if ($env:RUNNER_ENVIRONMENT -cne 'github-hosted') { throw 'Hosted orphan fixture required.' }
New-Item -ItemType Directory -Path $DataRoot | Out-Null
Invoke-Checked 'icacls.exe' @($DataRoot,'/inheritance:r','/grant:r','*S-1-5-18:(OI)(CI)F','*S-1-5-32-544:(OI)(CI)F') | Out-Null
$fixture = Join-Path $DataRoot 'installation-status.txt'
Write-PrivateText $fixture 'synthetic orphan'
$fixtureHash = (Get-FileHash -LiteralPath $fixture).Hash
$parent = Split-Path -Parent $DataRoot
$priorOrphans = @(Get-ChildItem -LiteralPath $parent -Directory -Filter 'NusaRiksa-arsip-*' | Select-Object -ExpandProperty Name)
Invoke-Setup '/MODE=client' $false
if ((Get-FileHash -LiteralPath $fixture).Hash -ne $fixtureHash) { throw 'Blocked setup changed orphan.' }
Invoke-Setup '/MODE=client /ARCHIVEOLDDATA /SERVERURL=https://server.example.test:8443' $true
Assert-Mode 'client'
Assert-NoServer
$orphans = @(Get-ChildItem -LiteralPath $parent -Directory -Filter 'NusaRiksa-arsip-*' | Where-Object Name -notin $priorOrphans)
if ($orphans.Count -ne 1 -or (Get-FileHash -LiteralPath (Join-Path $orphans[0].FullName 'installation-status.txt')).Hash -ne $fixtureHash) { throw 'Orphan archive differs.' }
Invoke-Uninstall
Assert-NotLink $orphans[0].FullName
Remove-Item -LiteralPath $orphans[0].FullName -Recurse -Force
Write-Output 'PASS: explicit orphan archive permits new install and preserves old data; silent default rejected.'
$blockers = @()
try {
    foreach ($port in @(3000,55432)) {
        $listener = New-Object Net.Sockets.TcpListener([Net.IPAddress]::Loopback,$port)
        $listener.ExclusiveAddressUse = $true
        $listener.Start()
        $blockers += $listener
    }
    Invoke-Setup '/MODE=server' $true
    if ($AppPort -le 3000 -or $DbPort -le 55432) { throw 'Default collision did not select alternatives.' }
    if ((Get-Content -LiteralPath (Join-Path $AppRoot 'local-port.txt') -Raw) -cne [string]$AppPort) { throw 'Desktop port marker mismatch.' }
    foreach ($listener in $blockers) { if (-not $listener.Server.IsBound) { throw 'Existing listener was disturbed.' } }
    Write-Output 'PASS: real occupied default ports select persistent alternatives without stopping other listeners.'
} finally { foreach ($listener in $blockers) { $listener.Stop() } }
Assert-Mode 'server'
if (Test-Path -LiteralPath (Join-Path $AppRoot 'NusaRiksa.exe')) { throw 'Headless server contains desktop.' }
foreach ($name in @($DbService,$AppService)) {
    if ((Get-Service -Name $name -ErrorAction Stop).Status -ne 'Running') { throw 'Server service is not running.' }
}
Wait-Ready
$manager = Join-Path $AppRoot 'NusaRiksaManager.exe'
$managerScript = Join-Path $AppRoot 'tools\manager.ps1'
if (-not (Test-Path -LiteralPath $manager -PathType Leaf)) { throw 'Manager missing on Server.' }
$managerBuilt = Join-Path (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path 'desktop\target\x86_64-pc-windows-msvc\release\NusaRiksaManager.exe'
if ((Get-FileHash -LiteralPath $manager).Hash -ne (Get-FileHash -LiteralPath $managerBuilt).Hash) { throw 'Manager differs from build.' }
$ps = Join-Path ([Environment]::SystemDirectory) 'WindowsPowerShell\v1.0\powershell.exe'
function Assert-ManagerStatus([string]$Expected) {
    # Match the native launcher: explicit installed script, no profile, capture
    # the native exit code before parsing output, and reject malformed JSON.
    $raw = @(& $ps -NoLogo -NoProfile -NonInteractive -File $managerScript -Action status)
    $code = $LASTEXITCODE
    Write-Output ('Manager status exit=' + $code + ' lines=' + $raw.Count)
    if ($code -ne 0 -or $raw.Count -ne 1) { throw 'Manager status command failed.' }
    $state = ConvertFrom-Json -InputObject ([string]$raw[0])
    $allowed = @('Running','Stopped','StartPending','StopPending','ContinuePending','PausePending','Paused','Missing')
    if ($state.mode -cnotin @('server','standalone') -or $state.application -cnotin $allowed -or $state.database -cnotin $allowed) {
        throw 'Manager status schema incorrect.'
    }
    Write-Output ('Manager status: mode=' + $state.mode + ' application=' + $state.application + ' database=' + $state.database)
    if ($state.mode -cne 'server' -or $state.application -cne $Expected -or $state.database -cne $Expected) {
        throw 'Manager status incorrect.'
    }
}
Assert-ManagerStatus 'Running'
& (Join-Path $PSScriptRoot 'initial-setup-smoke.ps1')
$oldFixture = $env:NR_MANAGER_CI
try {
    $env:NR_MANAGER_CI = '1'
    Invoke-Checked $Node @((Join-Path $Application 'scripts\windows-manager-fixture.js'),(Join-Path $DataRoot 'admin\provision.env'),(Join-Path $DataRoot 'config\application.env'))
} finally { $env:NR_MANAGER_CI = $oldFixture }
$preservedFiles = @((Join-Path $DataRoot 'config\application.env'),(Join-Path $DataRoot 'config\server.json'),(Join-Path $DataRoot 'admin\provision.env'))
$preservedHashes = @($preservedFiles | ForEach-Object { (Get-FileHash -LiteralPath $_).Hash })
$password = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes((New-Random 32)))
foreach ($action in @('stop','start','restart','backup','verify','rehearse')) {
    Write-Output ('Testing Manager action: ' + $action)
    if ($action -in @('backup','verify','rehearse')) {
        $result = @($password | & $ps -NoLogo -NoProfile -NonInteractive -File $managerScript -Action $action -PasswordFromStdin)
    } else { $result = @(& $ps -NoLogo -NoProfile -NonInteractive -File $managerScript -Action $action) }
    $code = $LASTEXITCODE
    $result | Write-Output
    if ($code -ne 0) { throw ('Manager action failed: ' + $action + ' exit=' + $code) }
    if ($action -eq 'rehearse' -and -not @($result | Where-Object { $_ -match '^PASS: isolated restore; migrations=\d+ evidence=2 mfa=1 pending=0$' }).Count) {
        throw 'Nonempty evidence and MFA restore proof missing.'
    }
    if ($action -eq 'rehearse' -and -not @($result | Where-Object { $_ -ceq 'PASS: isolated runtime privileges, interrupted cutover, activation and rollback verified.' }).Count) { throw 'Recovery cutover proof missing.' }
    if ($action -eq 'rehearse' -and -not @($result | Where-Object { $_ -ceq 'PASS: recovery objects removed; live database identity preserved.' }).Count) { throw 'Recovery cleanup proof missing.' }
    if ($action -eq 'stop') {
        if ((Get-Service $DbService).Status -ne 'Stopped' -or (Get-Service $AppService).Status -ne 'Stopped') { throw 'Manager stop failed.' }
        Assert-ManagerStatus 'Stopped'
    }
    if ($action -in @('start','restart')) { Wait-Ready; Assert-ManagerStatus 'Running' }
}
$backups = Join-Path $DataRoot 'admin\backups'
$packages = @(Get-ChildItem -LiteralPath $backups -Directory)
if ($packages.Count -ne 1 -or $packages[0].Name -notmatch '^backup-') { throw 'Unexpected backup staging residue.' }
$package = $packages[0].FullName
$expected = @('manifest.json','SHA256SUMS.txt.enc','database.dump.enc','application.env.enc','provision.env.enc','server.json.enc') | Sort-Object
if (Compare-Object $expected @(Get-ChildItem -LiteralPath $package -Force | Select-Object -ExpandProperty Name | Sort-Object)) { throw 'Unexpected encrypted backup payload.' }
$copy = Join-Path $DataRoot 'admin\portable-copy'
Copy-Item -LiteralPath $package -Destination $copy -Recurse
try {
    $result = @($password | & $ps -NoLogo -NoProfile -NonInteractive -File $managerScript -Action rehearse -PasswordFromStdin -PackageDirectory $copy)
    $code = $LASTEXITCODE
    $result | Write-Output
    if ($code -ne 0 -or -not @($result | Where-Object { $_ -match '^PASS: isolated restore; migrations=\d+ evidence=2 mfa=1 pending=0$' }).Count) { throw 'Copied package recovery failed.' }
    if (-not @($result | Where-Object { $_ -ceq 'PASS: isolated runtime privileges, interrupted cutover, activation and rollback verified.' }).Count) { throw 'Copied package cutover proof missing.' }
    if (-not @($result | Where-Object { $_ -ceq 'PASS: recovery objects removed; live database identity preserved.' }).Count) { throw 'Copied package cleanup proof missing.' }
    Wait-Ready
    Assert-ManagerStatus 'Running'
    function Assert-RejectedPackage([string]$InputPassword,[ValidateSet('manifest-authentication','decrypt-file')][string]$ExpectedStage) {
        $ErrorActionPreference = 'Continue'
        $rejection = @($InputPassword | & $ps -NoLogo -NoProfile -NonInteractive -File $managerScript -Action verify -PasswordFromStdin -PackageDirectory $copy 2>&1)
        $code = $LASTEXITCODE
        if ($code -ne 1) { throw ('Unexpected invalid-package exit: ' + $code) }
        $pattern = '^Backup package failure: operation=open stage=' + $ExpectedStage + ' code=[A-Z0-9_]+$'
        if (@($rejection | Where-Object { [string]$_ -cmatch $pattern }).Count -ne 1) {
            throw ('Expected package rejection stage missing: ' + $ExpectedStage)
        }
        Write-Output ('PASS: expected package rejection stage=' + $ExpectedStage + ' exit=' + $code)
    }
    Assert-RejectedPackage ([Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes((New-Random 32)))) 'manifest-authentication'
    $encrypted = Join-Path $copy 'database.dump.enc'
    $stream = [IO.File]::Open($encrypted,[IO.FileMode]::Open,[IO.FileAccess]::ReadWrite)
    try {
        $first = $stream.ReadByte()
        $stream.Position = 0
        $stream.WriteByte([byte]($first -bxor 1))
    } finally { $stream.Dispose() }
    Assert-RejectedPackage $password 'decrypt-file'
} finally {
    $password = $null
    Remove-Item -LiteralPath $copy -Recurse -Force
}
if (@(Get-ChildItem -LiteralPath $backups -Directory).Count -ne 1) { throw 'Decrypted staging directory remains.' }
$afterRecoveryHashes = @($preservedFiles | ForEach-Object { (Get-FileHash -LiteralPath $_).Hash })
for ($i=0; $i -lt $preservedFiles.Count; $i++) {
    if ($preservedHashes[$i] -cne $afterRecoveryHashes[$i]) { throw 'Live configuration or credentials changed during rehearsal.' }
}
Write-Output 'PASS: Manager Server payload, service actions, authenticated backup, copied package restore, evidence/MFA and rejection checks.'
# Inspect the persisted journal and require matching start/outcome records.
$auditDir = Join-Path $DataRoot 'admin\manager-audit'
$records = @(Get-ChildItem -LiteralPath $auditDir -File | ForEach-Object {
    Get-Content -LiteralPath $_.FullName -Raw | ConvertFrom-Json
})
if ($records.Count -ne 18) { throw ('Unexpected Manager journal record count: ' + $records.Count) }
foreach ($group in @($records | Group-Object operation)) {
    if ($group.Count -ne 2 -or @($group.Group | Where-Object result -eq 'started').Count -ne 1 -or
        @($group.Group | Where-Object result -in @('succeeded','failed')).Count -ne 1) { throw 'Incomplete Manager journal operation.' }
    foreach ($record in $group.Group) {
        if (Compare-Object @('action','actorSid','operation','result','utc','version') @($record.PSObject.Properties.Name | Sort-Object) -CaseSensitive) { throw 'Unexpected Manager journal fields.' }
    }
}
if (@($records | Where-Object { $_.action -eq 'verify' -and $_.result -eq 'failed' }).Count -ne 2) { throw 'Rejected backup operations not audited.' }
$view = @(& $ps -NoLogo -NoProfile -NonInteractive -File $managerScript -Action audit)
$code = $LASTEXITCODE
if ($code -ne 0 -or @($view | Where-Object { $_ -cmatch '^[0-9]{4}-.* \| verify \| failed \| S-[0-9-]+ \| [a-f0-9]{32}$' }).Count -ne 2) { throw 'Manager journal view failed.' }
$restorePassword = $password
# The prior copied-package exercise clears the variable; obtain a new known package.
$restorePassword = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes((New-Random 32)))
$null = $restorePassword | & $ps -NoLogo -NoProfile -NonInteractive -File $managerScript -Action backup -PasswordFromStdin
if ($LASTEXITCODE -ne 0) { throw 'Active restore fixture backup failed.' }
$result = @($restorePassword | & $ps -NoLogo -NoProfile -NonInteractive -File $managerScript -Action restore -PasswordFromStdin -ConfirmRestore)
$restoreExit = $LASTEXITCODE
$result | Write-Output
if ($restoreExit -ne 0 -or -not @($result | Where-Object { $_ -ceq 'PASS: active restore completed; previous database retained.' }).Count) { throw 'Active restore failed.' }
Wait-Ready
Assert-ManagerStatus 'Running'
# Exercise actual restore-recover against both interrupted journal states.
# Only this disposable hosted runner reconstructs fault states; never remove a
# commit marker on an operator installation.
if ($env:GITHUB_ACTIONS -cne 'true' -or $env:RUNNER_ENVIRONMENT -cne 'github-hosted') { throw 'Hosted restore fixture required.' }
$adminRoot = Join-Path $DataRoot 'admin'
$pendingRestore = Join-Path $adminRoot 'active-restore-pending'
$fixture = Join-Path $Application 'scripts\windows-active-restore-fixture.js'
$provision = Join-Path $adminRoot 'provision.env'
function Invoke-RestoreFixture([string]$Phase,[string]$Journal) {
    Invoke-Checked $Node @($fixture,$provision,$Journal,$Phase)
}
function Get-CompletedRestore {
    @(Get-ChildItem -LiteralPath $adminRoot -Directory | Where-Object Name -cmatch '^active-restore-complete-[a-f0-9]{32}$')
}
function Move-ToInterruptedRestore([string]$Completed,[bool]$Committed) {
    Assert-NotLink $Completed
    if (Test-Path -LiteralPath $pendingRestore) { throw 'Unexpected pending restore.' }
    Set-Service -Name $AppService -StartupType Disabled
    Stop-Service -Name $AppService
    (Get-Service -Name $AppService).WaitForStatus('Stopped',[TimeSpan]::FromSeconds(40))
    [IO.Directory]::Move($Completed,$pendingRestore)
    if (-not $Committed) { Remove-Item -LiteralPath (Join-Path $pendingRestore 'commit.json') -Force }
}
function Invoke-InterruptedRecovery {
    $output = @(& $ps -NoLogo -NoProfile -NonInteractive -File $managerScript -Action restore-recover)
    $recoverExit = $LASTEXITCODE
    $output | Write-Output
    if ($recoverExit -ne 0 -or -not @($output | Where-Object { $_ -ceq 'PASS: interrupted restore resolved.' }).Count) { throw 'Interrupted restore recovery failed.' }
    if (Test-Path -LiteralPath $pendingRestore) { throw 'Pending restore not closed.' }
    Wait-Ready
    Assert-ManagerStatus 'Running'
    if ((Get-CimInstance Win32_Service -Filter "Name='$AppService'").StartMode -ne 'Auto') { throw 'Application startup policy not recovered.' }
}
$completed = @(Get-CompletedRestore)
if ($completed.Count -ne 1) { throw 'Expected exactly one completed restore.' }
Invoke-RestoreFixture 'mark' $completed[0].FullName
Move-ToInterruptedRestore $completed[0].FullName $true
Invoke-InterruptedRecovery
$completed = @(Get-CompletedRestore)
if ($completed.Count -ne 1) { throw 'Expected exactly one recovered journal.' }
Invoke-RestoreFixture 'postcommit' $completed[0].FullName
$priorJournals = @($completed | Select-Object -ExpandProperty Name)
# Restore the same backup again: the old active slot contains the newer marker.
$latestRestorePackage = @(Get-ChildItem -LiteralPath $backups -Directory | Where-Object Name -match '^backup-' | Sort-Object Name -Descending | Select-Object -First 1)
if ($latestRestorePackage.Count -ne 1) { throw 'Backup missing.' }
$result = @($restorePassword | & $ps -NoLogo -NoProfile -NonInteractive -File $managerScript -Action restore -PasswordFromStdin -ConfirmRestore -PackageDirectory $latestRestorePackage[0].FullName)
$restoreExit = $LASTEXITCODE
$result | Write-Output
if ($restoreExit -ne 0 -or -not @($result | Where-Object { $_ -ceq 'PASS: active restore completed; previous database retained.' }).Count) { throw 'Second restore failed.' }
$newJournal = @(Get-CompletedRestore | Where-Object Name -notin $priorJournals)
if ($newJournal.Count -ne 1) { throw 'New restore journal missing.' }
Invoke-RestoreFixture 'fresh' $newJournal[0].FullName
Move-ToInterruptedRestore $newJournal[0].FullName $false
Invoke-InterruptedRecovery
$recoveredJournal = @(Get-CompletedRestore | Where-Object Name -notin $priorJournals)
if ($recoveredJournal.Count -ne 1) { throw 'Recovered rollback journal missing.' }
Invoke-RestoreFixture 'rollback' $recoveredJournal[0].FullName
$portablePassword = $restorePassword
$restorePassword = $null
if (Test-Path -LiteralPath (Join-Path $DataRoot 'admin\active-restore-pending')) { throw 'Restore journal still pending.' }
$restoreHashes = @($preservedFiles | ForEach-Object { (Get-FileHash -LiteralPath $_).Hash })
if (Compare-Object $preservedHashes $restoreHashes) { throw 'Restore changed live configuration.' }
$auditHashes = @(Get-ChildItem -LiteralPath $auditDir -File | Sort-Object Name | ForEach-Object { (Get-FileHash -LiteralPath $_.FullName).Hash })
Write-Output 'PASS: Manager administrative journal, rejected actions and restricted history.'
$generatedConfig = [IO.Path]::ChangeExtension($Wrapper,'.xml')
if (-not (Test-Path -LiteralPath $generatedConfig -PathType Leaf)) { throw 'Generated WinSW configuration missing.' }
$keys = Join-Path $DataRoot 'config\application.env'
$server = Join-Path $DataRoot 'config\server.json'
if ((Get-Content -LiteralPath $server -Raw) -cne '{"mode":"local"}') { throw 'Server opened network without explicit configuration.' }
$before = (Get-FileHash -LiteralPath $keys).Hash
$serverBefore = (Get-FileHash -LiteralPath $server).Hash
Invoke-Setup '/MODE=client' $false
Assert-Mode 'server'
Invoke-Uninstall
if (Test-Path -LiteralPath $generatedConfig) { throw 'Generated service configuration remains after uninstall.' }
if (Get-Service $DbService,$AppService -ErrorAction SilentlyContinue) { throw 'Server services remain.' }
if (-not (Test-Path -LiteralPath (Join-Path $DataRoot 'database\PG_VERSION')) -or
    (Get-FileHash -LiteralPath $keys).Hash -ne $before -or
    (Get-FileHash -LiteralPath $server).Hash -ne $serverBefore) { throw 'Server data changed during uninstall.' }
$retainedAudit = @(Get-ChildItem -LiteralPath $auditDir -File | Sort-Object Name | ForEach-Object { (Get-FileHash -LiteralPath $_.FullName).Hash })
if (Compare-Object $auditHashes $retainedAudit) { throw 'Manager journal changed during uninstall.' }
Invoke-Setup '/MODE=standalone' $false
if ((Get-FileHash -LiteralPath $keys).Hash -ne $before) { throw 'Retained data changed on blocked install.' }
Write-Output 'PASS: headless server, collision and preserved data.'
$retainedMarker = Join-Path $DataRoot 'admin\retained-installation.json'
if (-not (Test-Path -LiteralPath $retainedMarker -PathType Leaf)) { throw 'Retained marker missing.' }
Invoke-Setup '/MODE=server /REATTACH' $true
Assert-Mode 'server'
Wait-Ready
Assert-ManagerStatus 'Running'
$reattached = @(Get-CompletedRestore | Where-Object Name -notin $priorJournals)
if ($reattached.Count -ne 1) { throw 'Reattached journal missing.' }
Invoke-RestoreFixture 'rollback' $reattached[0].FullName
if (Test-Path -LiteralPath $retainedMarker) { throw 'Retained marker not consumed.' }
$reattachHashes = @($preservedFiles | ForEach-Object { (Get-FileHash -LiteralPath $_).Hash })
if (Compare-Object $preservedHashes $reattachHashes) { throw 'Reattach changed keys or configuration.' }
# Reproduce the prior UAT failure state using a real provisioned test cluster.
# The failure history is synthetic, but the service detach and repair are real.
if ($env:RUNNER_ENVIRONMENT -cne 'github-hosted') { throw 'Hosted repair fixture required.' }
Remove-OwnedService $AppService $Wrapper
Remove-OwnedService $DbService (Join-Path $PgBin 'pg_ctl.exe')
for ($attempt=0; $attempt -lt 30 -and (Get-Service $DbService,$AppService -ErrorAction SilentlyContinue); $attempt++) { Start-Sleep -Seconds 1 }
if (Get-Service $DbService,$AppService -ErrorAction SilentlyContinue) { throw 'Repair fixture service remains.' }
$history = Join-Path $DataRoot 'installation-status.txt'
Write-PrivateText $history (@('acl-secured','initdb','configure-database','register-database-service','start-database-service','provision-database','{"status":"PASS","postgresMajor":17,"migrations":37}','configure-application','register-application-service','start-application-service','application-readiness','FAILED application-readiness RuntimeException') -join [Environment]::NewLine)
$programParent = Split-Path -Parent $AppRoot
$priorArchives = @(Get-ChildItem -LiteralPath $programParent -Directory -Filter 'NusaRiksa-repair-*' | Select-Object -ExpandProperty Name)
Invoke-Setup '/MODE=standalone /REPAIR' $false
Invoke-Setup '/MODE=server' $false
Invoke-Setup '/MODE=server /REPAIR' $true
Assert-Mode 'server'
Wait-Ready
Assert-ManagerStatus 'Running'
if (Test-Path -LiteralPath $retainedMarker) { throw 'Repair marker not consumed.' }
if (Compare-Object $preservedHashes @($preservedFiles | ForEach-Object { (Get-FileHash -LiteralPath $_).Hash })) { throw 'Repair changed protected configuration.' }
Invoke-RestoreFixture 'rollback' $reattached[0].FullName
$archives = @(Get-ChildItem -LiteralPath $programParent -Directory -Filter 'NusaRiksa-repair-*' | Where-Object Name -notin $priorArchives)
if ($archives.Count -ne 1 -or -not (Test-Path -LiteralPath (Join-Path $archives[0].FullName 'installation-mode.txt'))) { throw 'Repair archive missing.' }
Assert-NotLink $archives[0].FullName
Remove-Item -LiteralPath $archives[0].FullName -Recurse -Force
Write-Output 'PASS: failed-install repair preserves original cluster, keys and data; incorrect mode and ordinary reinstall rejected.'
Invoke-Uninstall
if (-not (Test-Path -LiteralPath $retainedMarker -PathType Leaf)) { throw 'Retained marker not recreated.' }
Write-Output 'PASS: explicit reinstall reattached original database and preserved keys, OID and data.'
# Fresh destination on the same disposable host: new cluster, credentials,
# and keys. Source directory is retained unchanged while destination recovers.
if ($env:RUNNER_ENVIRONMENT -cne 'github-hosted') { throw 'Hosted portable fixture required.' }
$sourceRoot = $DataRoot + '-fixture-' + [Guid]::NewGuid().ToString('N')
$sourceProvisionHash = (Get-FileHash -LiteralPath (Join-Path $DataRoot 'admin\provision.env')).Hash
$sourceApplicationHash = (Get-FileHash -LiteralPath (Join-Path $DataRoot 'config\application.env')).Hash
$packageName = $latestRestorePackage[0].Name
Assert-NotLink $DataRoot
[IO.Directory]::Move($DataRoot,$sourceRoot)
try {
    Invoke-Setup '/MODE=server' $true
    Assert-Mode 'server'
    Wait-Ready
    $destinationProvision = Join-Path $DataRoot 'admin\provision.env'
    $destinationApp = Join-Path $DataRoot 'config\application.env'
    $destinationProvisionHash = (Get-FileHash -LiteralPath $destinationProvision).Hash
    $destinationAppHash = (Get-FileHash -LiteralPath $destinationApp).Hash
    if ($destinationProvisionHash -ceq $sourceProvisionHash -or $destinationAppHash -ceq $sourceApplicationHash) { throw 'Destination was not independently provisioned.' }
    $packagePath = Join-Path (Join-Path $sourceRoot 'admin\backups') $packageName
    $output = @($portablePassword | & $ps -NoLogo -NoProfile -NonInteractive -File $managerScript -Action restore-portable -PasswordFromStdin -ConfirmRestore -PackageDirectory $packagePath)
    $portableExit = $LASTEXITCODE
    $output | Write-Output
    if ($portableExit -ne 0 -or -not @($output | Where-Object { $_ -ceq 'PASS: portable restore completed with destination credentials.' }).Count) { throw 'Portable restore failed.' }
    Wait-Ready
    Assert-ManagerStatus 'Running'
    if ((Get-FileHash -LiteralPath $destinationProvision).Hash -cne $destinationProvisionHash -or (Get-FileHash -LiteralPath $destinationApp).Hash -ceq $destinationAppHash) { throw 'Incorrect portable identity preservation.' }
    $journal = @(Get-CompletedRestore)
    if ($journal.Count -ne 1 -or (Test-Path -LiteralPath (Join-Path $journal[0].FullName 'portable.env'))) { throw 'Portable journal cleanup failed.' }
    Invoke-RestoreFixture 'fresh' $journal[0].FullName
    if ((Get-FileHash -LiteralPath (Join-Path $sourceRoot 'admin\provision.env')).Hash -cne $sourceProvisionHash -or (Get-FileHash -LiteralPath (Join-Path $sourceRoot 'config\application.env')).Hash -cne $sourceApplicationHash) { throw 'Source configuration changed.' }
    Write-Output 'PASS: independent fresh cluster portable recovery; source preserved and destination credentials retained.'
    Invoke-Uninstall
    Assert-NotLink $DataRoot
    Remove-Item -LiteralPath $DataRoot -Recurse -Force
    if (Test-Path -LiteralPath $DataRoot) { throw 'Synthetic destination cleanup failed.' }
} finally { $portablePassword = $null }
Assert-NotLink $sourceRoot
Remove-Item -LiteralPath $sourceRoot -Recurse -Force
if (Test-Path -LiteralPath $sourceRoot) { throw 'Synthetic source cleanup failed.' }
# Every native invocation above has an explicit exit assertion. The last
# intentionally rejected child may leave LASTEXITCODE=1 in the host.
# GitHub Actions' Windows PowerShell wrapper otherwise propagates that stale
# value even after all assertions and cleanup succeeded. Do not catch failures:
# this success exit is reached only after the final cleanup assertion.
Write-Output ('PASS: installation modes smoke completed; last native exit=' + $LASTEXITCODE)
exit 0
