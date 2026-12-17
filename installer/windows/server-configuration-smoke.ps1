# CI only; called with the installed services and disposable standard-user client.
param([Parameter(Mandatory=$true)][string]$Scratch,[Parameter(Mandatory=$true)][scriptblock]$OnLanReady)
. (Join-Path $PSScriptRoot 'common.ps1')
Read-InstalledPorts
. (Join-Path $PSScriptRoot 'server-firewall.ps1')
Assert-Admin
if ($env:GITHUB_ACTIONS -ne 'true' -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted') { throw 'Disposable hosted CI required.' }
$configRoot = Join-Path $DataRoot 'config'
$serverFile = Join-Path $configRoot 'server.json'
$envFile = Join-Path $configRoot 'application.env'
$configure = Join-Path $AppRoot 'tools\configure-server.ps1'
$localHash = (Get-FileHash -LiteralPath $serverFile).Hash
$envHash = (Get-FileHash -LiteralPath $envFile).Hash
$dbPid = (Get-CimInstance Win32_Service -Filter "Name='$DbService'").ProcessId
$fixture = Join-Path (Join-Path $DataRoot 'admin') ('lan-ci-' + [Guid]::NewGuid().ToString('N'))
$rootPath = $null
$root = $null
$openssl = Join-Path $env:ProgramFiles 'Git\usr\bin\openssl.exe'
function Invoke-LanOpenSsl([string[]]$Arguments) {
    $ErrorActionPreference = 'Continue'
    $null = & $openssl @Arguments 2>&1
    if ($LASTEXITCODE -ne 0) { throw 'Synthetic LAN certificate generation failed.' }
}
function Assert-Local {
    Wait-Ready
    if ((Get-FileHash -LiteralPath $serverFile).Hash -ne $localHash -or
        (Get-FileHash -LiteralPath $envFile).Hash -ne $envHash -or (Get-OwnedRule) -or
        (Test-Path -LiteralPath (Join-Path $configRoot 'server-change-pending'))) { throw 'Local rollback was not preserved.' }
}
try {
    Assert-Local
    $lock = Open-ServerConfigurationLock $configRoot
    try {
        $rejected = $false
        try { & $configure -Local } catch { $rejected = $_.Exception.Message -match 'akses eksklusif' }
        if (-not $rejected) { throw 'Concurrent configuration was not rejected.' }
    } finally { $lock.Dispose() }
    Write-Output 'PASS: exclusive server configuration lock.'
    $private = @(Get-NetIPAddress -AddressFamily IPv4 -AddressState Preferred |
        Where-Object IPAddress -match '^(10\.|192\.168\.|172\.(1[6-9]|2[0-9]|3[01])\.)' |
        Sort-Object InterfaceIndex | Select-Object -First 1)
    if ($private.Count -ne 1) { throw 'Private IPv4 fixture interface required.' }
    $address = $private[0].IPAddress
    $reservation = New-Object Net.Sockets.TcpListener([Net.IPAddress]::Parse($address),0)
    try { $reservation.Start(); $port = $reservation.LocalEndpoint.Port } finally { $reservation.Stop() }
    if ($port -lt 1024 -or $port -in @($AppPort,$DbPort)) { throw 'Invalid fixture port.' }
    $origin = 'https://' + $address + ':' + $port
    New-Item -ItemType Directory -Path $fixture | Out-Null
    $ca = Join-Path $fixture 'root.pem'
    $caKey = Join-Path $fixture 'root.key'
    $leaf = Join-Path $fixture 'leaf.pem'
    $key = Join-Path $fixture 'leaf.key'
    $csr = Join-Path $fixture 'leaf.csr'
    $ext = Join-Path $fixture 'leaf.ext'
    $der = Join-Path $fixture 'root.cer'
    $json = Join-Path $fixture 'server.json'
    Invoke-LanOpenSsl @('req','-x509','-newkey','rsa:2048','-nodes','-keyout',$caKey,'-out',$ca,'-days','1','-subj',('/CN=NusaRiksa LAN CI '+[Guid]::NewGuid().ToString('N')),'-addext','basicConstraints=critical,CA:TRUE,pathlen:0','-addext','keyUsage=critical,keyCertSign,cRLSign')
    Invoke-LanOpenSsl @('req','-newkey','rsa:2048','-nodes','-keyout',$key,'-out',$csr,'-subj',('/CN='+$address))
    Write-PrivateText $ext ([string]::Join([Environment]::NewLine,@('basicConstraints=critical,CA:FALSE','keyUsage=critical,digitalSignature,keyEncipherment','extendedKeyUsage=serverAuth',('subjectAltName=IP:'+$address),'')))
    Invoke-LanOpenSsl @('x509','-req','-in',$csr,'-CA',$ca,'-CAkey',$caKey,'-CAcreateserial','-out',$leaf,'-days','1','-extfile',$ext)
    Invoke-LanOpenSsl @('x509','-in',$ca,'-outform','DER','-out',$der)
    Remove-Item -LiteralPath $caKey,$csr,$ext,(Join-Path $fixture 'root.srl') -Force
    $root = [Security.Cryptography.X509Certificates.X509Certificate2]::new($der)
    $candidateRoot = 'Cert:\LocalMachine\Root\' + $root.Thumbprint
    if (Test-Path -LiteralPath $candidateRoot) { throw 'Unexpected pre-existing CI CA.' }
    $rootPath = $candidateRoot
    $config = @{mode='lan';origin=$origin;bindAddress=$address;clientNetworks=@($address+'/32')}
    Write-PrivateText $json ($config | ConvertTo-Json -Compress)
    $messages = New-Object 'System.Collections.Generic.List[string]'
    $failed = $false
    try {
        & $configure -ConfigFile $json -CertificateFile $leaf -PrivateKeyFile $key |
            ForEach-Object {
                $line = [string]$_
                $messages.Add($line)
                Write-Output $line
            }
    } catch {
        $failed = $true
        # Never print the raw exception message, arguments or contents of config/key files.
        $record = $_
        $exception = $record.Exception
        while ($exception) {
            Write-Output ('Untrusted LAN diagnostic: type=' + $exception.GetType().FullName +
                ' HRESULT=' + $exception.HResult + ' line=' + $record.InvocationInfo.ScriptLineNumber)
            if ($exception -is [Net.WebException]) {
                Write-Output ('Untrusted LAN network status: ' + $exception.Status)
            }
            $exception = $exception.InnerException
        }
    }
    $readinessFailure = $messages.Contains('Konfigurasi baru gagal pada tahap: verify-readiness')
    $trustRejected = $messages.Contains('TLS trust validation rejected configuration.')
    $rollbackReported = $messages.Contains('PASS: konfigurasi sebelumnya dipulihkan.')
    Write-Output ('Untrusted LAN markers: failed=' + $failed + ' readiness=' + $readinessFailure +
        ' trust=' + $trustRejected + ' rollback=' + $rollbackReported + ' messages=' + $messages.Count)
    # Check the actual retained state independently of the expected diagnostic markers.
    # A preflight rejection or missing marker is not accepted as a rollback pass.
    Assert-Local
    if (-not $failed -or -not $readinessFailure -or -not $trustRejected -or -not $rollbackReported) {
        throw 'Untrusted TLS did not trigger verified configuration rollback.'
    }
    Write-Output 'PASS: untrusted LAN certificate rolled back to local mode.'
    $store = [Security.Cryptography.X509Certificates.X509Store]::new('Root','LocalMachine')
    try {
        $store.Open([Security.Cryptography.X509Certificates.OpenFlags]::ReadWrite)
        $store.Add($root)
    } finally { $store.Dispose() }
    if (-not (Test-Path -LiteralPath $rootPath)) { throw 'Synthetic LAN CA import failed.' }
    & $configure -ConfigFile $json -CertificateFile $leaf -PrivateKeyFile $key
    $active = Get-Content -LiteralPath $serverFile -Raw | ConvertFrom-Json
    if ($active.origin -cne $origin -or $active.mode -cne 'lan') { throw 'LAN configuration not active.' }
    $active | Add-Member -NotePropertyName port -NotePropertyValue $port
    Assert-RuleScope $active
    if (@(Get-NetTCPConnection -State Listen -LocalPort $AppPort -ErrorAction SilentlyContinue).Count) { throw 'Alternative HTTP listener still active.' }
    $dbListeners = @(Get-NetTCPConnection -State Listen -LocalPort $DbPort)
    if ($dbListeners.Count -ne 1 -or $dbListeners[0].LocalAddress -ne '127.0.0.1') { throw 'Database no longer loopback-only.' }
    $oldSetup = $env:NR_SETUP_CI
    try {
        $env:NR_SETUP_CI = '1'
        Invoke-Checked $Node @(('--env-file='+(Join-Path $DataRoot 'admin\provision.env')),(Join-Path $Application 'scripts\windows-setup-ci.js'))
    } finally { $env:NR_SETUP_CI = $oldSetup }
    Write-PrivateText (Join-Path $Scratch 'lan-origin.txt') $origin
    & $OnLanReady
    $manager = Join-Path $AppRoot 'tools\manager.ps1'
    $shell = Join-Path ([Environment]::SystemDirectory) 'WindowsPowerShell\v1.0\powershell.exe'
    $password = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes((New-Random 32)))
    try {
        $password | & $shell -NoLogo -NoProfile -NonInteractive -File $manager -Action backup -PasswordFromStdin
        if ($LASTEXITCODE -ne 0) { throw 'LAN backup failed.' }
        $backup = Get-ChildItem -LiteralPath (Join-Path $DataRoot 'admin\backups') -Directory | Where-Object Name -match '^backup-' | Sort-Object Name -Descending | Select-Object -First 1
        foreach ($name in @('gateway-chain.pem.enc','gateway-key.pem.enc')) {
            if (-not (Test-Path -LiteralPath (Join-Path $backup.FullName $name) -PathType Leaf)) { throw 'Encrypted TLS identity missing.' }
        }
        $password | & $shell -NoLogo -NoProfile -NonInteractive -File $manager -Action verify -PasswordFromStdin
        if ($LASTEXITCODE -ne 0) { throw 'LAN backup verification failed.' }
        Write-Output 'PASS: encrypted LAN TLS identity backup and verification.'
    } finally { $password = $null }
    & $configure -Local
    Assert-Local
    # Simulate an interrupted prepared transaction with a stopped application.
    # Recovery must restore the previous config and retained identity bytes.
    $pending = Join-Path $configRoot 'server-change-pending'
    $previous = Join-Path $pending 'previous'
    New-Item -ItemType Directory -Path $pending | Out-Null
    New-Item -ItemType Directory -Path $previous | Out-Null
    foreach ($name in @('server.json','gateway-chain.pem','gateway-key.pem')) {
        $source = Join-Path $configRoot $name
        if (Test-Path -LiteralPath $source) { [IO.File]::WriteAllBytes((Join-Path $previous $name),[IO.File]::ReadAllBytes($source)) }
    }
    Write-PrivateText (Join-Path $pending 'prepared') 'prepared'
    Stop-Service -Name $AppService
    (Get-Service -Name $AppService).WaitForStatus('Stopped',[TimeSpan]::FromSeconds(40))
    Write-PrivateText $serverFile 'invalid simulated interruption'
    & $configure -Recover
    Assert-Local
    if ((Get-CimInstance Win32_Service -Filter "Name='$DbService'").ProcessId -ne $dbPid) { throw 'Database service was restarted.' }
    Write-Output 'PASS: installed LAN activation, scoped firewall, standard-user client, local transition and prepared recovery.'
} finally {
    try {
        if (Test-Path -LiteralPath (Join-Path $configRoot 'server-change-pending\prepared')) { & $configure -Recover }
        $current = Get-Content -LiteralPath $serverFile -Raw | ConvertFrom-Json
        if ($current.mode -eq 'lan') { & $configure -Local }
    } finally {
        try {
            if ($rootPath -and (Test-Path -LiteralPath $rootPath)) {
                Remove-Item -LiteralPath $rootPath -Force
                if (Test-Path -LiteralPath $rootPath) { throw 'Synthetic LAN CA remained in trust store.' }
            }
            if ($root) { $root.Dispose() }
        } finally {
            if (Test-Path -LiteralPath $fixture) { Remove-Item -LiteralPath $fixture -Recurse -Force }
        }
    }
}
