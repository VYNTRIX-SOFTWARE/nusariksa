[CmdletBinding(DefaultParameterSetName='Local')]
param(
    [Parameter(Mandatory=$true,ParameterSetName='Local')][switch]$Local,
    [Parameter(Mandatory=$true,ParameterSetName='Lan')][string]$ConfigFile,
    [Parameter(Mandatory=$true,ParameterSetName='Lan')][string]$CertificateFile,
    [Parameter(Mandatory=$true,ParameterSetName='Lan')][string]$PrivateKeyFile,
    [Parameter(Mandatory=$true,ParameterSetName='Recover')][switch]$Recover
)
. (Join-Path $PSScriptRoot 'common.ps1')
Assert-Admin
Read-InstalledPorts
$ConfigRoot = Join-Path $DataRoot 'config'
$Pending = Join-Path $ConfigRoot 'server-change-pending'
$Previous = Join-Path $Pending 'previous'
$Candidate = Join-Path $Pending 'candidate'
$Prepared = Join-Path $Pending 'prepared'
. (Join-Path $PSScriptRoot 'server-firewall.ps1')
$IdentityNames = @('gateway-chain.pem','gateway-key.pem')
$ConfigNames = @('server.json') + $IdentityNames
Assert-NotLink $AppRoot
Assert-NotLink $DataRoot
Assert-NotLink $ConfigRoot
if (-not (Assert-OwnedService $AppService $Wrapper)) { throw 'Layanan aplikasi NusaRiksa tidak ditemukan.' }
if ((Get-Service -Name $DbService).Status -ne 'Running') { throw 'Database NusaRiksa belum berjalan.' }

function Get-CheckedConfiguration([string]$Directory) {
    Assert-NotLink $Directory
    $output = @(& $Node (Join-Path $Application 'scripts\windows-validate-transport.js') $Directory ([string]$AppPort) ([string]$DbPort))
    if ($LASTEXITCODE -ne 0 -or $output.Count -ne 1) { throw 'Konfigurasi atau identitas TLS tidak valid.' }
    return ($output[0] | ConvertFrom-Json)
}
function Stop-Application {
    $service = Get-Service -Name $AppService
    if ($service.Status -ne 'Stopped') {
        Stop-Service -Name $AppService -ErrorAction Stop
        $service.WaitForStatus('Stopped',[TimeSpan]::FromSeconds(40))
    }
}
function Test-ApplicationListener($Config) {
    $service = Get-CimInstance Win32_Service -Filter "Name='$AppService'"
    if ($service.State -ne 'Running' -or $service.ProcessId -eq 0) { return $false }
    $listeners = @(Get-NetTCPConnection -State Listen -LocalPort $Config.port -ErrorAction SilentlyContinue |
        Where-Object LocalAddress -eq $Config.bindAddress)
    if ($listeners.Count -ne 1) { return $false }
    $process = Get-CimInstance Win32_Process -Filter ("ProcessId=" + $listeners[0].OwningProcess)
    if (-not $process -or $process.ParentProcessId -ne $service.ProcessId -or $process.ExecutablePath -ine $Node) { return $false }
    $all = @(Get-NetTCPConnection -State Listen -OwningProcess $process.ProcessId -ErrorAction SilentlyContinue)
    return ($all.Count -eq 1 -and $all[0].LocalAddress -eq $Config.bindAddress -and $all[0].LocalPort -eq $Config.port)
}
function Wait-ConfigurationReady($Config) {
    if ($Config.mode -eq 'lan') {
        $assigned = @(Get-NetIPAddress -AddressFamily IPv4 -IPAddress $Config.bindAddress -ErrorAction SilentlyContinue)
        if ($assigned.Count -ne 1) { throw 'Alamat bind tidak terpasang secara unik pada server.' }
        $uri = [Uri]$Config.origin
        $resolved = @([Net.Dns]::GetHostAddresses($uri.Host) | ForEach-Object IPAddressToString | Sort-Object -Unique)
        if ($resolved.Count -ne 1 -or $resolved[0] -ne $Config.bindAddress) { throw 'Origin tidak menunjuk ke alamat bind server.' }
    }
    for ($i = 0; $i -lt 12; $i++) {
        try {
            $request = [Net.HttpWebRequest]::Create($Config.origin + '/ready')
            $request.Proxy = $null
            $request.AllowAutoRedirect = $false
            $request.Timeout = 2000
            $request.ReadWriteTimeout = 2000
            $response = $request.GetResponse()
            try {
                $reader = New-Object IO.StreamReader($response.GetResponseStream())
                try { $body = $reader.ReadToEnd() | ConvertFrom-Json } finally { $reader.Dispose() }
                if ([int]$response.StatusCode -eq 200 -and $body.status -ceq 'ready' -and (Test-ApplicationListener $Config)) { return }
            } finally { $response.Dispose() }
        } catch [Net.WebException] {
            if ($_.Exception.Response) { $_.Exception.Response.Dispose() }
            # Certificate failures are not bypassed or retried as HTTP.
            if ($_.Exception.Status -eq [Net.WebExceptionStatus]::TrustFailure) { throw 'Identitas HTTPS tidak dipercaya oleh Windows server.' }
        }
        Start-Sleep -Seconds 1
    }
    throw 'Readiness konfigurasi tidak berhasil.'
}
function Copy-Protected([string]$Source,[string]$Destination,[int]$Limit) {
    $item = Get-Item -LiteralPath $Source -Force
    Assert-NotLink $item.FullName
    if ($item.PSIsContainer -or $item.FullName -notmatch '^[A-Za-z]:\\' -or $item.Length -lt 1 -or $item.Length -gt $Limit) {
        throw 'Berkas konfigurasi atau identitas tidak valid.'
    }
    if (Test-Path -LiteralPath $Destination) { Assert-NotLink $Destination }
    $bytes = [IO.File]::ReadAllBytes($item.FullName)
    if ($bytes.Length -lt 1 -or $bytes.Length -gt $Limit) { throw 'Ukuran berkas tidak valid.' }
    # Create files with the protected destination ACL, never source ACL.
    [IO.File]::WriteAllBytes($Destination,$bytes)
}
function Apply-Files([string]$Source,[switch]$Restore) {
    Assert-NotLink $Source
    foreach ($name in $IdentityNames) {
        $from = Join-Path $Source $name
        $to = Join-Path $ConfigRoot $name
        if (Test-Path -LiteralPath $from) {
            Copy-Protected $from $to 131072
        } elseif ($Restore -and (Test-Path -LiteralPath $to)) {
            Assert-NotLink $to
            Remove-Item -LiteralPath $to -Force
        }
    }
    $temporary = Join-Path $ConfigRoot ('server-' + [Guid]::NewGuid().ToString('N') + '.tmp')
    try {
        Copy-Protected (Join-Path $Source 'server.json') $temporary 16384
        $target = Join-Path $ConfigRoot 'server.json'
        if (Test-Path -LiteralPath $target) {
            Assert-NotLink $target
            Replace-ConfigurationFile $temporary $target
        } else { [IO.File]::Move($temporary,$target) }
    } finally {
        if (Test-Path -LiteralPath $temporary) { Remove-Item -LiteralPath $temporary -Force }
    }
}
function Write-ConfigurationFailure($Record,[string]$Phase) {
    # Log exception types and source lines only, never secret-bearing messages.
    $exception = $Record.Exception
    while ($exception) {
        Write-Output ('Configuration diagnostic: phase=' + $Phase + ' type=' + $exception.GetType().FullName + ' HRESULT=' + $exception.HResult + ' line=' + $Record.InvocationInfo.ScriptLineNumber)
        $exception = $exception.InnerException
    }
}
function Restore-Previous {
    Assert-NotLink $Pending
    Assert-NotLink $Prepared
    $old = Get-CheckedConfiguration $Previous
    Stop-Application
    Remove-OwnedRule
    Apply-Files $Previous -Restore
    Start-Service -Name $AppService
    Wait-ConfigurationReady $old
    Add-OwnedRule $old
    Assert-RuleScope $old
    Write-Output 'PASS: konfigurasi sebelumnya dipulihkan.'
}
function Close-PreparedTransaction {
    # Rename before deleting so a partial cleanup cannot destroy a pending backup.
    $completed = Join-Path $ConfigRoot ('server-change-complete-' + [Guid]::NewGuid().ToString('N'))
    [IO.Directory]::Move($Pending,$completed)
    try { Remove-Item -LiteralPath $completed -Recurse -Force }
    catch { Write-Warning 'Konfigurasi selesai; berkas cleanup terlindungi masih perlu diperiksa.' }
}
$configurationLock = Open-ServerConfigurationLock $ConfigRoot
try {
if (Test-Path -LiteralPath ($AppRoot + '-update-pending')) { throw 'Update recovery pending; rerun updater.' }
if (Test-Path -LiteralPath (Join-Path $DataRoot 'admin\active-restore-pending')) { throw 'Active restore pending.' }
if ($PSCmdlet.ParameterSetName -eq 'Recover') {
    if (-not (Test-Path -LiteralPath $Prepared)) { throw 'Tidak ada transaksi konfigurasi yang siap dipulihkan.' }
    try {
        Restore-Previous
        Close-PreparedTransaction
    } catch {
        Write-ConfigurationFailure $_ 'recover'
        try { Remove-OwnedRule } catch { }
        try { Stop-Application } catch { }
        throw 'Pemulihan belum terverifikasi; pertahankan data pemulihan.'
    }
    return
}
if (Test-Path -LiteralPath $Pending) { throw 'Transaksi sebelumnya belum selesai. Periksa dan gunakan -Recover; jangan hapus data.' }
$preflightStage = 'read-current-configuration'
try {
    $old = Get-CheckedConfiguration $ConfigRoot
    $preflightStage = 'verify-current-firewall'
    Assert-RuleScope $old
    $preflightStage = 'verify-current-readiness'
    Wait-ConfigurationReady $old
} catch {
    Write-Output ('Konfigurasi belum diubah; pemeriksaan awal gagal pada tahap: ' + $preflightStage)
    Write-ConfigurationFailure $_ $preflightStage
    throw
}
$mutated = $false
$ownsPending = $false
$stage = 'prepare'
try {
    New-Item -ItemType Directory -Path $Pending | Out-Null
    $ownsPending = $true
    New-Item -ItemType Directory -Path $Previous,$Candidate | Out-Null
    foreach ($name in $ConfigNames) {
        $source = Join-Path $ConfigRoot $name
        if (Test-Path -LiteralPath $source) { Copy-Protected $source (Join-Path $Previous $name) 131072 }
    }
    if ($PSCmdlet.ParameterSetName -eq 'Lan') {
        Copy-Protected $ConfigFile (Join-Path $Candidate 'server.json') 16384
        Copy-Protected $CertificateFile (Join-Path $Candidate 'gateway-chain.pem') 131072
        Copy-Protected $PrivateKeyFile (Join-Path $Candidate 'gateway-key.pem') 65536
    } else { Write-PrivateText (Join-Path $Candidate 'server.json') '{"mode":"local"}' }
    $next = Get-CheckedConfiguration $Candidate
    if ($PSCmdlet.ParameterSetName -eq 'Lan' -and $next.mode -ne 'lan') { throw 'Mode LAN diperlukan.' }
    Write-PrivateText $Prepared 'prepared'
    $mutated = $true
    $stage = 'stop-service'
    Stop-Application
    $stage = 'apply-configuration'
    Remove-OwnedRule
    Apply-Files $Candidate
    $stage = 'start-service'
    Start-Service -Name $AppService
    $stage = 'verify-readiness'
    Wait-ConfigurationReady $next
    $stage = 'apply-firewall'
    Add-OwnedRule $next
    Assert-RuleScope $next
    $stage = 'commit'
    Close-PreparedTransaction
    Write-Output ('PASS: konfigurasi server aktif: ' + $next.mode)
} catch {
    Write-Output ('Konfigurasi baru gagal pada tahap: ' + $stage)
    Write-ConfigurationFailure $_ $stage
    if ($_.Exception.Message -ceq 'Identitas HTTPS tidak dipercaya oleh Windows server.') {
        Write-Output 'TLS trust validation rejected configuration.'
    }
    if ($mutated) {
        try {
            Restore-Previous
            Close-PreparedTransaction
        } catch {
            Write-ConfigurationFailure $_ 'rollback'
            # Fail closed if rollback itself cannot be verified. Retain recovery data.
            try { Remove-OwnedRule } catch { }
            try { Stop-Application } catch { }
            throw 'Pemulihan belum terverifikasi. Layanan dihentikan jika memungkinkan; pertahankan transaksi dan gunakan -Recover setelah masalah diperbaiki.'
        }
    } elseif ($ownsPending -and (Test-Path -LiteralPath $Pending)) {
        Assert-NotLink $Pending
        Remove-Item -LiteralPath $Pending -Recurse -Force
    }
    throw 'Konfigurasi baru tidak diterapkan.'
}

} finally { $configurationLock.Dispose() }
