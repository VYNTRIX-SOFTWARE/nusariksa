# CI-only: execute the installed desktop and synthetic fixture under a disposable standard user.
param(
    [Parameter(Mandatory=$true)][string]$Scratch,
    [Parameter(Mandatory=$true)][ValidateSet('untrusted','trusted','removed','lan')][string]$Phase
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$log = Join-Path $Scratch ('output\e2e-' + $Phase + '.log')
$resultPath = Join-Path $Scratch ('output\result-' + $Phase + '.json')
try {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    $groups = & whoami.exe /groups /fo csv /nh | Out-String
    if ($LASTEXITCODE -ne 0 -or $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator) -or $groups -notmatch 'S-1-16-8192(?:[^0-9]|$)') {
        throw 'Desktop fixture requires a medium-integrity, non-administrator process.'
    }
    $expected = [IO.File]::ReadAllText((Join-Path $Scratch 'user.sid')).Trim()
    if ($identity.User.Value -ne $expected) { throw 'Unexpected fixture identity.' }
    $appRoot = Join-Path ([Environment]::GetFolderPath('ProgramFiles')) 'NusaRiksa'
    $application = Join-Path $appRoot 'application'
    $node = Join-Path $appRoot 'runtime\node.exe'
    $env:TEMP = Join-Path $Scratch 'output'
    $env:TMP = $env:TEMP
    $env:USERPROFILE = [Environment]::GetFolderPath('UserProfile')
    $env:LOCALAPPDATA = [Environment]::GetFolderPath('LocalApplicationData')
    $env:APPDATA = [Environment]::GetFolderPath('ApplicationData')
    if (-not $env:USERPROFILE -or -not $env:LOCALAPPDATA -or -not $env:APPDATA) { throw 'Fixture profile not loaded.' }
    # Do not inherit CI credentials or provisioning secrets in the test process.
    Get-ChildItem Env: | Where-Object {
        $_.Name -match 'TOKEN|SECRET|PASSWORD|^NR_|^DATABASE_URL$|^EVIDENCE_|^MFA_|^WEBVIEW2_'
    } | ForEach-Object { Remove-Item -LiteralPath ('Env:' + $_.Name) }
    $env:GITHUB_ACTIONS = 'true'
    if ($Phase -eq 'untrusted') {
        $manager = Join-Path $appRoot 'tools\manager.ps1'
        $shell = Join-Path ([Environment]::SystemDirectory) 'WindowsPowerShell\v1.0\powershell.exe'
        $lines = @(& $shell -NoLogo -NoProfile -NonInteractive -File $manager -Action status)
        $code = $LASTEXITCODE
        if ($code -ne 0 -or $lines.Count -ne 1) { throw 'Standard-user Manager status failed.' }
        $state = ConvertFrom-Json -InputObject ([string]$lines[0])
        if ($state.mode -cne 'standalone' -or $state.application -cne 'Stopped' -or $state.database -cne 'Running') { throw 'Unexpected standard-user Manager status.' }
        & $shell -NoLogo -NoProfile -NonInteractive -File $manager -Action stop | Out-Null
        if ($LASTEXITCODE -eq 0 -or (Get-Service -Name NusaRiksa-Database).Status -ne 'Running') { throw 'Standard user performed privileged Manager action.' }
        $adminFile = Join-Path ([Environment]::GetFolderPath('CommonApplicationData')) 'NusaRiksa\admin\provision.env'
        $denied = $false
        try { $stream = [IO.File]::OpenRead($adminFile); $stream.Dispose() } catch [UnauthorizedAccessException] { $denied = $true }
        if (-not $denied) { throw 'Standard user can access protected credentials.' }
        & $shell -NoLogo -NoProfile -NonInteractive -File $manager -Action audit | Out-Null
        if ($LASTEXITCODE -eq 0) { throw 'Standard user can read Manager administrative journal.' }
        Add-Content -LiteralPath $log -Encoding UTF8 -Value 'PASS: standard-user Manager status, privileged action denied and protected credentials denied.'
        $env:NR_MANAGER_E2E_EXE = Join-Path $appRoot 'NusaRiksaManager.exe'
        $env:DATABASE_URL = [IO.File]::ReadAllText((Join-Path $Scratch 'database.url')).Trim()
    }
    $env:NR_DESKTOP_TLS_DIR = Join-Path $Scratch 'tls'
    $env:NR_DESKTOP_TLS_PHASE = $Phase
    if ($Phase -eq 'lan') {
        $env:NR_DESKTOP_LAN_ORIGIN = [IO.File]::ReadAllText((Join-Path $Scratch 'lan-origin.txt')).Trim()
        # The actual standard user must not be able to read protected server files.
        $protected = Join-Path ([Environment]::GetFolderPath('CommonApplicationData')) 'NusaRiksa\config\gateway-key.pem'
        $denied = $false
        try {
            $stream = [IO.File]::OpenRead($protected)
            $stream.Dispose()
        } catch [UnauthorizedAccessException] { $denied = $true }
        if (-not $denied) { throw 'Standard user can read protected TLS key.' }
        Add-Content -LiteralPath $log -Encoding UTF8 -Value 'PASS: standard user denied protected TLS key.'
    }
    $env:NR_DESKTOP_E2E_EXE = Join-Path $appRoot 'NusaRiksa.exe'
    $env:NR_DESKTOP_E2E_STANDARD_USER = '1'
    $runtimeRoot = Join-Path ([Environment]::GetEnvironmentVariable('ProgramFiles(x86)')) 'Microsoft\EdgeWebView\Application'
    $versions = @(Get-ChildItem -LiteralPath $runtimeRoot -Directory -ErrorAction SilentlyContinue | Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName 'msedgewebview2.exe') } | Select-Object -ExpandProperty Name)
    Add-Content -LiteralPath $log -Encoding UTF8 -Value ('PASS: disposable standard user, medium integrity; installed WebView2 versions: ' + ($versions -join ', '))
    Set-Location -LiteralPath $application
    # Use a held Process handle and separate raw streams: Windows PowerShell
    # can wrap native stderr as ErrorRecords even for a successful child.
    $stdout = Join-Path $Scratch ('output\stdout-' + $Phase + '.txt')
    $stderr = Join-Path $Scratch ('output\stderr-' + $Phase + '.txt')
    $scriptPath = Join-Path $application 'scripts\maturity-browser-e2e.js'
    $child = Start-Process -FilePath $node -ArgumentList ('"' + $scriptPath + '"') -WorkingDirectory $application -RedirectStandardOutput $stdout -RedirectStandardError $stderr -PassThru
    try {
        [void]$child.Handle
        if (-not $child.WaitForExit(1100000)) {
            & taskkill.exe /PID $child.Id /T /F | Out-Null
            throw 'Node fixture exceeded time budget.'
        }
        $code = $child.ExitCode
        foreach ($stream in @($stdout,$stderr)) {
            if (Test-Path -LiteralPath $stream) {
                Add-Content -LiteralPath $log -Encoding UTF8 -Value ([IO.File]::ReadAllText($stream))
            }
        }
        if ($null -eq $code) { throw 'Node fixture exit code unavailable.' }
        Add-Content -LiteralPath $log -Encoding UTF8 -Value ('Node fixture exit code: ' + $code)
        $result = @{phase=$Phase; nodeExitCode=$code; userSid=$identity.User.Value} | ConvertTo-Json -Compress
        [IO.File]::WriteAllText($resultPath,$result)
    } finally { $child.Dispose() }
    exit $code
} catch {
    Add-Content -LiteralPath $log -Encoding UTF8 -Value ('Desktop fixture launcher failed: ' + $_.Exception.Message)
    exit 1
} finally {
    Remove-Item Env:DATABASE_URL -ErrorAction SilentlyContinue
}
