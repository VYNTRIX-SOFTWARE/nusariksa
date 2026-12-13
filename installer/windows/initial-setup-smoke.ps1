# Exercise the actual installed setup process and private pipe on the first
# empty synthetic server database. The GUI is separately verified in manual UAT.
if ($env:GITHUB_ACTIONS -cne 'true' -or $env:RUNNER_ENVIRONMENT -cne 'github-hosted') { throw 'Hosted setup fixture required.' }
. (Join-Path $AppRoot 'tools\initial-setup-process.ps1')
function Invoke-SetupFixture([string]$Attempt) {
    $p = Start-InitialSetupProcess
    try {
        $task = $p.StandardOutput.ReadLineAsync()
        if (-not $task.Wait(15000)) { throw 'Setup status timeout.' }
        $state = $task.Result | ConvertFrom-Json
        if ($Attempt -eq 'configured') {
            if ($state.status -cne 'configured' -or -not $p.WaitForExit(10000) -or $p.ExitCode -ne 0) { throw 'Setup did not reject an already configured database.' }
            return
        }
        if ($state.status -cne 'ready' -or $state.code -cnotmatch '^[a-f0-9]{64}$') { throw 'Expected empty database setup.' }
        $password = if ($Attempt -eq 'same-code') { [string]$state.code } else { 'Synthetic-manager-recovery-fixture-2026' }
        $code = if ($Attempt -eq 'wrong-code') { '0' * 64 } else { [string]$state.code }
        $json = ConvertTo-Json -Compress -InputObject @{
            institutionName='Recovery Fixture BPR';institutionKind='BPR';email='recovery-fixture@example.test'
            password=$password;confirmation=$password;code=$code
        }
        $p.StandardInput.WriteLine([Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($json)))
        $p.StandardInput.Close()
        $task = $p.StandardOutput.ReadLineAsync()
        if (-not $task.Wait(30000)) { throw 'Setup result timeout.' }
        $result = $task.Result | ConvertFrom-Json
        if (-not $p.WaitForExit(10000)) { throw 'Setup process did not exit.' }
        if ($Attempt -eq 'create') {
            if ($p.ExitCode -ne 0 -or $result.status -cne 'created') { throw 'Administrator bootstrap failed.' }
        } else {
            if ($p.ExitCode -eq 0 -or $result.status -cne 'error') { throw 'Invalid setup credential accepted.' }
        }
    } finally {
        if (-not $p.HasExited) { $p.Kill(); $p.WaitForExit() }
        $p.Dispose()
    }
}
# Closing the old private pipe without a submission must not create an account.
# A newly issued process-local code must differ and reject the previous code.
$previous = Start-InitialSetupProcess
try {
    $task = $previous.StandardOutput.ReadLineAsync()
    if (-not $task.Wait(15000)) { throw 'Previous setup status timeout.' }
    $oldState = $task.Result | ConvertFrom-Json
    if ($oldState.status -cne 'ready' -or $oldState.code -cnotmatch '^[a-f0-9]{64}
Invoke-SetupFixture 'configured'
Write-Output 'PASS: installed initial setup pipe, default-code rejection, administrator creation and configured database protection.'
) { throw 'Expected previous setup authorization.' }
    $previous.StandardInput.Close()
    if (-not $previous.WaitForExit(10000) -or $previous.ExitCode -eq 0) { throw 'Abandoned authorization unexpectedly succeeded.' }
} finally {
    if (-not $previous.HasExited) { $previous.Kill(); $previous.WaitForExit() }
    $previous.Dispose()
}
$replacement = Start-InitialSetupProcess
try {
    $task = $replacement.StandardOutput.ReadLineAsync()
    if (-not $task.Wait(15000)) { throw 'Replacement setup status timeout.' }
    $newState = $task.Result | ConvertFrom-Json
    if ($newState.status -cne 'ready' -or $newState.code -cnotmatch '^[a-f0-9]{64}
Invoke-SetupFixture 'configured'
Write-Output 'PASS: installed initial setup pipe, default-code rejection, administrator creation and configured database protection.'
 -or $newState.code -ceq $oldState.code) { throw 'Replacement authorization invalid.' }
    $json = ConvertTo-Json -Compress -InputObject @{
        institutionName='Recovery Fixture BPR';institutionKind='BPR';email='recovery-fixture@example.test'
        password='Synthetic-manager-recovery-fixture-2026';confirmation='Synthetic-manager-recovery-fixture-2026';code=$oldState.code
    }
    $replacement.StandardInput.WriteLine([Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($json)))
    $replacement.StandardInput.Close()
    $task = $replacement.StandardOutput.ReadLineAsync()
    if (-not $task.Wait(30000)) { throw 'Replacement result timeout.' }
    $result = $task.Result | ConvertFrom-Json
    if (-not $replacement.WaitForExit(10000) -or $replacement.ExitCode -eq 0 -or $result.status -cne 'error') { throw 'Previous setup authorization accepted.' }
} finally {
    if (-not $replacement.HasExited) { $replacement.Kill(); $replacement.WaitForExit() }
    $replacement.Dispose()
}
Invoke-SetupFixture 'same-code'
Invoke-SetupFixture 'wrong-code'
Invoke-SetupFixture 'create'
Invoke-SetupFixture 'configured'
Write-Output 'PASS: installed initial setup pipe, default-code rejection, administrator creation and configured database protection.'
