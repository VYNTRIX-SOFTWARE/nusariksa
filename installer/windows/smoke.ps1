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
    $stageLog = Get-Content -LiteralPath $setupLog -Raw
    foreach ($marker in @('NR_PROGRESS:initdb','NR_PROGRESS:provision-database','NR_PROGRESS:application-readiness','NR_PROGRESS:complete')) {
        if (-not $stageLog.Contains($marker)) { throw ('Missing installer progress marker: ' + $marker) }
    }
    Write-Output 'PASS: actual setup receives provisioning progress events.'
    Read-InstalledPorts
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
# Reproduce UAT collision in the actual WinSW child process, without
# changing the host's global environment or starting an unrelated database.
if ($env:GITHUB_ACTIONS -ne 'true' -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted') { throw 'Disposable hosted runner required.' }
$wrapperXml = [IO.Path]::ChangeExtension($Wrapper,'.xml')
Assert-NotLink $wrapperXml
$originalXml = [IO.File]::ReadAllText($wrapperXml)
if ($originalXml -notmatch '</service>') { throw 'Unexpected service XML.' }
$fixtureXml = $originalXml.Replace('</service>', @'
  <env name="DATABASE_URL" value="postgresql://wrong.invalid/not-nusariksa"/>
  <env name="PORT" value="39999"/>
  <env name="APP_ORIGIN" value="https://wrong.invalid"/>
  <env name="PGHOST" value="wrong.invalid"/>
  <env name="PGSSLMODE" value="require"/>
  <env name="EVIDENCE_ENCRYPTION_KEY" value="wrong"/>
  <env name="MFA_ENCRYPTION_KEY" value="wrong"/>
</service>
'@)
try {
    Stop-Service -Name $AppService
    (Get-Service -Name $AppService).WaitForStatus('Stopped',[TimeSpan]::FromSeconds(40))
    Write-PrivateText $wrapperXml $fixtureXml
    Start-Service -Name $AppService
    Wait-Ready
    Write-Output 'PASS: actual Windows service ignores inherited application and PG environment collision.'
} finally {
    if ((Get-Service -Name $AppService).Status -ne 'Stopped') {
        Stop-Service -Name $AppService
        (Get-Service -Name $AppService).WaitForStatus('Stopped',[TimeSpan]::FromSeconds(40))
    }
    Write-PrivateText $wrapperXml $originalXml
    Start-Service -Name $AppService
    Wait-Ready
}
# Bind the installed executable to the binary built from this checkout.
$builtDesktop = Join-Path (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path 'desktop\target\x86_64-pc-windows-msvc\release\NusaRiksa.exe'
$installedDesktop = Join-Path $AppRoot 'NusaRiksa.exe'
if ((Get-FileHash -LiteralPath $builtDesktop -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $installedDesktop -Algorithm SHA256).Hash) { throw 'Installed desktop binary differs from build.' }
Write-Output ('PASS: installed desktop SHA-256 matches build: ' + (Get-FileHash -LiteralPath $installedDesktop -Algorithm SHA256).Hash.ToLowerInvariant())
# Verify an actual desktop window can be opened before uninstall.
$desktop = Start-Process -FilePath (Join-Path $AppRoot 'NusaRiksa.exe') -PassThru
try {
    $opened = $false
    for ($i = 0; $i -lt 30; $i++) {
        $desktop.Refresh()
        if ($desktop.HasExited) { throw 'Desktop terminated unexpectedly.' }
        if ($desktop.MainWindowHandle -ne 0 -and $desktop.MainWindowTitle -like 'NusaRiksa*') { $opened = $true; break }
        Start-Sleep -Seconds 1
    }
    if (-not $opened) { throw 'Desktop window did not open.' }
    Write-Output 'PASS: native desktop window startup.'
} finally {
    if (-not $desktop.HasExited) {
        # A visible HWND may appear before WebView2 initialization completes.
        # Wait for a responsive connection window before posting WM_CLOSE.
        [void]$desktop.Handle
        $sent = $false
        for ($attempt = 0; $attempt -lt 30; $attempt++) {
            $desktop.Refresh()
            if ($desktop.HasExited) { break }
            if ($desktop.MainWindowHandle -ne 0 -and $desktop.Responding) {
                $sent = $desktop.CloseMainWindow()
                if ($sent) { break }
            }
            Start-Sleep -Seconds 1
        }
        if (-not $sent -or -not $desktop.WaitForExit(30000) -or $desktop.ExitCode -ne 0) {
            $desktop.Refresh()
            Write-Output ('Desktop close diagnostic: sent=' + $sent + ' exited=' + $desktop.HasExited)
            if (-not $desktop.HasExited) { Stop-Process -Id $desktop.Id -Force }
            throw 'Desktop did not close cleanly.'
        }
        Write-Output 'PASS: native desktop closed cleanly.'
    }
}
# Reuse the existing synthetic business browser scenarios through the installed Tauri executable.
if ($env:GITHUB_ACTIONS -ne 'true') { throw 'Desktop fixture smoke requires a disposable CI runner.' }
$adminEnv = Join-Path $DataRoot 'admin\provision.env'
$owner = @(Get-Content -LiteralPath $adminEnv | Where-Object { $_.StartsWith('NR_OWNER_URL=') })
if ($owner.Count -ne 1) { throw 'Test database configuration invalid.' }
# WebView2 150+ ignores process-local debugging switches for elevated hosts.
# Keep installer/service checks elevated, but run the exact installed EXE as a fresh standard user.
# Never change machine debugging policy or downgrade the WebView2 runtime.
$fixtureName = 'nrci-' + [Guid]::NewGuid().ToString('N').Substring(0,12)
$scratch = Join-Path ([Environment]::GetFolderPath('CommonApplicationData')) $fixtureName
$fixtureUser = $null
$rootCert = $null
$rootPath = $null
$databaseUrl = $owner[0].Substring('NR_OWNER_URL='.Length)
try {
    Stop-Service -Name $AppService
    (Get-Service -Name $AppService).WaitForStatus('Stopped',[TimeSpan]::FromSeconds(40))
    $password = ConvertTo-SecureString ('Nr!a9' + (New-Random 32)) -AsPlainText -Force
    $fixtureUser = New-LocalUser -Name $fixtureName -Password $password -Description 'Disposable NusaRiksa synthetic CI test'
    $sid = $fixtureUser.SID.Value
    $users = Get-LocalGroup -SID 'S-1-5-32-545'
    if (-not @(Get-LocalGroupMember -Group $users | Where-Object { $_.SID.Value -eq $sid }).Count) {
        Add-LocalGroupMember -Group $users -Member $fixtureUser
    }
    New-Item -ItemType Directory -Path $scratch | Out-Null
    Invoke-Checked 'icacls.exe' @($scratch,'/inheritance:r','/grant:r','*S-1-5-18:(OI)(CI)F','*S-1-5-32-544:(OI)(CI)F',('*'+$sid+':(OI)(CI)RX')) | Out-Null
    New-Item -ItemType Directory -Path (Join-Path $scratch 'output') | Out-Null
    Grant-Path (Join-Path $scratch 'output') ('*'+$sid) '(OI)(CI)M'
    Write-PrivateText (Join-Path $scratch 'database.url') $databaseUrl
    Write-PrivateText (Join-Path $scratch 'user.sid') $sid
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'desktop-smoke-user.ps1') -Destination (Join-Path $scratch 'run.ps1')
    # Generate an administrator-owned, one-day CA and one loopback leaf.
    # Never import certificates supplied by the standard user or modify trust policy.
    $tls = Join-Path $scratch 'tls'
    New-Item -ItemType Directory -Path $tls | Out-Null
    $openssl = Join-Path $env:ProgramFiles 'Git\usr\bin\openssl.exe'
    function Invoke-FixtureOpenSsl([string[]]$OpenSslArgs) {
        $ErrorActionPreference = 'Continue'
        $null = & $openssl @OpenSslArgs 2>&1
        if ($LASTEXITCODE -ne 0) { throw ('TLS fixture OpenSSL failed: ' + $OpenSslArgs[0] + ' exit=' + $LASTEXITCODE) }
    }
    $ca = Join-Path $tls 'root.pem'
    $caKey = Join-Path $tls 'root.key'
    $leafKey = Join-Path $tls 'leaf.key'
    $leafCsr = Join-Path $tls 'leaf.csr'
    $leaf = Join-Path $tls 'leaf.pem'
    $ext = Join-Path $tls 'leaf.ext'
    $der = Join-Path $tls 'root.cer'
    Invoke-FixtureOpenSsl @('req','-x509','-newkey','rsa:2048','-nodes','-keyout',$caKey,'-out',$ca,'-days','1','-subj',('/CN=NusaRiksa-CI-'+$fixtureName),'-addext','basicConstraints=critical,CA:TRUE,pathlen:0','-addext','keyUsage=critical,keyCertSign,cRLSign')
    Invoke-FixtureOpenSsl @('req','-newkey','rsa:2048','-nodes','-keyout',$leafKey,'-out',$leafCsr,'-subj','/CN=127.0.0.1')
    Write-PrivateText $ext ([string]::Join([Environment]::NewLine,@('basicConstraints=critical,CA:FALSE','keyUsage=critical,digitalSignature,keyEncipherment','extendedKeyUsage=serverAuth','subjectAltName=IP:127.0.0.1','')))
    Invoke-FixtureOpenSsl @('x509','-req','-in',$leafCsr,'-CA',$ca,'-CAkey',$caKey,'-CAcreateserial','-out',$leaf,'-days','1','-extfile',$ext)
    Invoke-FixtureOpenSsl @('x509','-in',$ca,'-outform','DER','-out',$der)
    Remove-Item -LiteralPath $caKey,$leafCsr,$ext,(Join-Path $tls 'root.srl') -Force
    $rootCert = [Security.Cryptography.X509Certificates.X509Certificate2]::new($der)
    $candidatePath = 'Cert:\LocalMachine\Root\' + $rootCert.Thumbprint
    if (Test-Path -LiteralPath $candidatePath) { throw 'Unexpected pre-existing fixture trust.' }
    $rootPath = $candidatePath
    $credential = [System.Management.Automation.PSCredential]::new(($env:COMPUTERNAME+'\'+$fixtureName),$password)
    $shell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    function Invoke-StandardDesktopPhase([string]$Phase) {
        $launchArgs = '-NoProfile -NonInteractive -File "' + (Join-Path $scratch 'run.ps1') + '" -Scratch "' + $scratch + '" -Phase ' + $Phase
        $process = Start-Process -FilePath $shell -ArgumentList $launchArgs -Credential $credential -LoadUserProfile -WorkingDirectory $scratch -PassThru
        # Retain the process handle before waiting; otherwise ExitCode may be null.
        [void]$process.Handle
        if (-not $process.WaitForExit(1200000)) {
            & taskkill.exe /PID $process.Id /T /F | Out-Null
            throw ('Standard-user desktop E2E exceeded its time budget: ' + $Phase)
        }
        $log = Join-Path $scratch ('output\e2e-' + $Phase + '.log')
        if (-not (Test-Path -LiteralPath $log)) { throw ('Standard-user E2E produced no log: ' + $Phase) }
        $safeLog = [IO.File]::ReadAllText($log).Replace($databaseUrl,'[fixture database URL]')
        $databasePassword = ([Uri]$databaseUrl).UserInfo.Split(':',2)[1]
        if ($databasePassword) { $safeLog = $safeLog.Replace($databasePassword,'[fixture credential]') }
        Write-Output $safeLog
        $shellCode = $process.ExitCode
        $process.Dispose()
        $resultPath = Join-Path $scratch ('output\result-' + $Phase + '.json')
        if ($null -eq $shellCode) { throw ('Standard-user shell exit code unavailable: ' + $Phase) }
        Write-Output ('Standard-user shell exit code: ' + $shellCode)
        if ($shellCode -ne 0) { throw ('Standard-user desktop E2E failed: ' + $Phase + ' exit=' + $shellCode) }
        if (-not (Test-Path -LiteralPath $resultPath)) { throw ('Missing fixture result: ' + $Phase) }
        $result = Get-Content -LiteralPath $resultPath -Raw | ConvertFrom-Json
        if ($result.phase -cne $Phase -or $result.userSid -cne $sid -or $null -eq $result.nodeExitCode -or $result.nodeExitCode -ne 0) {
            throw ('Invalid fixture result: ' + $Phase)
        }
        if ($safeLog -notmatch '(?m)^PASS: fixture completed including cleanup\s*$') { throw ('Missing completion marker: ' + $Phase) }
        Write-Output ('PASS: standard-user phase completed: ' + $Phase)
    }
    Invoke-StandardDesktopPhase 'untrusted'
    Remove-Item -LiteralPath (Join-Path $scratch 'database.url') -Force
    $store = [Security.Cryptography.X509Certificates.X509Store]::new('Root','LocalMachine')
    try {
        $store.Open([Security.Cryptography.X509Certificates.OpenFlags]::ReadWrite)
        $store.Add($rootCert)
    } finally { $store.Dispose() }
    if (-not (Test-Path -LiteralPath $rootPath)) { throw 'TLS fixture CA import failed.' }
    Write-Output ('PASS: temporary machine CA installed: ' + $rootCert.Thumbprint)
    Invoke-StandardDesktopPhase 'trusted'
    Remove-Item -LiteralPath $rootPath -Force
    if (Test-Path -LiteralPath $rootPath) { throw 'TLS fixture CA removal failed.' }
    Write-Output 'PASS: temporary machine CA removed.'
    Invoke-StandardDesktopPhase 'removed'
    Start-Service -Name $AppService
    Wait-Ready
    & (Join-Path $PSScriptRoot 'server-configuration-smoke.ps1') -Scratch $scratch -OnLanReady { Invoke-StandardDesktopPhase 'lan' }
} finally {
    try {
        if ($rootPath -and (Test-Path -LiteralPath $rootPath)) {
            Remove-Item -LiteralPath $rootPath -Force
            if (Test-Path -LiteralPath $rootPath) { throw 'Temporary TLS root remained in trust store.' }
        }
        if ($rootCert) { $rootCert.Dispose() }
    } finally {
      try {
        if ($fixtureUser) {
            $fixtureIdentity = $env:COMPUTERNAME+'\'+$fixtureName
            Get-Process -IncludeUserName -ErrorAction SilentlyContinue | Where-Object { $_.UserName -eq $fixtureIdentity } | Stop-Process -Force -ErrorAction SilentlyContinue
            try {
                $profile = Get-CimInstance Win32_UserProfile -Filter ("SID='"+$fixtureUser.SID.Value+"'")
                if ($profile) {
                    for ($i = 0; $profile.Loaded -and $i -lt 15; $i++) {
                        Start-Sleep -Seconds 1
                        $profile = Get-CimInstance Win32_UserProfile -Filter ("SID='"+$fixtureUser.SID.Value+"'")
                        if (-not $profile) { break }
                    }
                    if ($profile) { $profile | Remove-CimInstance }
                }
            } finally { Remove-LocalUser -SID $fixtureUser.SID }
        }
    } finally {
        try {
            if (Test-Path -LiteralPath $scratch) { Remove-Item -LiteralPath $scratch -Recurse -Force }
        } finally {
            Start-Service -Name $AppService
            Wait-Ready
        }
      }
    }
}
$keys = Join-Path $DataRoot 'config\application.env'
$serverConfig = Join-Path $DataRoot 'config\server.json'
if ((Get-Content -LiteralPath $serverConfig -Raw) -cne '{"mode":"local"}') { throw 'Unexpected default server configuration.' }
$before = (Get-FileHash -LiteralPath $keys).Hash
$configBefore = (Get-FileHash -LiteralPath $serverConfig).Hash
Restart-Service -Name $AppService
Wait-Ready
if ((Get-FileHash -LiteralPath $keys).Hash -ne $before -or (Get-FileHash -LiteralPath $serverConfig).Hash -ne $configBefore) { throw 'Config changed after restart.' }
& (Join-Path $PSScriptRoot 'update-smoke.ps1')
$p = Start-Process -FilePath (Join-Path $AppRoot 'unins000.exe') -ArgumentList '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART' -Wait -PassThru
if ($p.ExitCode -ne 0) { throw 'Uninstall failed.' }
for ($attempt = 0; $attempt -lt 30 -and (Test-Path -LiteralPath $AppRoot); $attempt++) {
    Start-Sleep -Seconds 1
}
if (Test-Path -LiteralPath $AppRoot) {
    Assert-NotLink $AppRoot
    Get-ChildItem -LiteralPath $AppRoot -Force -Recurse |
        Select-Object -First 40 |
        ForEach-Object { Write-Output ('Remaining program entry: ' + $_.FullName.Substring($AppRoot.Length + 1)) }
    throw 'Standalone program directory remains.'
}
if (Get-Service $AppService,$DbService -ErrorAction SilentlyContinue) { throw 'Services remain.' }
if (-not (Test-Path -LiteralPath (Join-Path $DataRoot 'database\PG_VERSION')) -or (Get-FileHash -LiteralPath $keys).Hash -ne $before -or (Get-FileHash -LiteralPath $serverConfig).Hash -ne $configBefore) { throw 'Data, keys or server configuration lost.' }
foreach ($old in $prior) {
    if ((Get-Service -Name $old.Name).Status -ne $old.Status) { throw 'Existing PostgreSQL service changed.' }
}
Write-Output 'PASS: install, readiness, service identity, loopback, restart, uninstall preservation.'
