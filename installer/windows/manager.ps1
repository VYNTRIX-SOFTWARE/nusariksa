[CmdletBinding()]
param([Parameter(Mandatory=$true)][ValidateSet('status','start','stop','restart','network','local','recover','backup','verify','diagnostics','rehearse','audit','restore','restore-recover','restore-portable')][string]$Action,[switch]$Interactive,[switch]$PasswordFromStdin,[string]$PackageDirectory,[switch]$ConfirmRestore)
. (Join-Path $PSScriptRoot 'common.ps1')
. (Join-Path $PSScriptRoot 'server-firewall.ps1')
. (Join-Path $PSScriptRoot 'manager-package-process.ps1')
. (Join-Path $PSScriptRoot 'manager-audit.ps1')
if ($PSScriptRoot -ine (Join-Path $AppRoot 'tools')) { throw 'Invalid installed location.' }
Assert-NotLink $AppRoot
Assert-NotLink $PSScriptRoot
$modePath = Join-Path $AppRoot 'installation-mode.txt'
Assert-NotLink $modePath
$mode = Get-Content -LiteralPath $modePath -Raw
if ($mode -cnotin @('standalone','server')) { throw 'Manager requires a server installation.' }
function ServiceStatus([string]$Name) {
    $services = @(Get-Service -Name $Name -ErrorAction SilentlyContinue)
    if ($services.Count -eq 0) { return 'Missing' }
    if ($services.Count -ne 1 -or $services[0].Name -cne $Name) { throw 'Ambiguous service identity.' }
    $services[0].Refresh()
    return $services[0].Status.ToString()
}
if ($Action -eq 'status') {
    $snapshot = [ordered]@{mode=[string]$mode;application=(ServiceStatus $AppService);database=(ServiceStatus $DbService)}
    # Emit exactly one ASCII JSON object; never emit configuration or secrets.
    [Console]::Out.WriteLine((ConvertTo-Json -InputObject $snapshot -Compress))
    exit 0
}
Read-InstalledPorts
function Stop-ManagedService([string]$Name) {
    $s = Get-Service -Name $Name
    if ($s.Status -ne 'Stopped') { Stop-Service -Name $Name; $s.WaitForStatus('Stopped',[TimeSpan]::FromSeconds(40)) }
}
function Start-ManagedService([string]$Name) {
    $s = Get-Service -Name $Name
    if ($s.Status -ne 'Running') { Start-Service -Name $Name; $s.WaitForStatus('Running',[TimeSpan]::FromSeconds(40)) }
}
function Wait-ManagedDatabase {
    for ($attempt = 0; $attempt -lt 30; $attempt++) {
        & (Join-Path $PgBin 'pg_isready.exe') -h 127.0.0.1 -p $DbPort -d nusariksa -U nusariksa_app -t 1 -q
        if ($LASTEXITCODE -eq 0) { return }
        Start-Sleep -Seconds 1
    }
    throw 'Database not accepting connections.'
}
function Assert-LocalDatabase {
    $svc = Get-CimInstance Win32_Service -Filter "Name='$DbService'"
    $listeners = @(Get-NetTCPConnection -State Listen -LocalPort $DbPort -ErrorAction SilentlyContinue)
    if ($svc.State -ne 'Running' -or $listeners.Count -ne 1 -or $listeners[0].LocalAddress -ne '127.0.0.1') { throw 'Database listener is not ready or not local.' }
    $proc = Get-CimInstance Win32_Process -Filter ('ProcessId=' + $listeners[0].OwningProcess)
    if (-not $proc -or $proc.ExecutablePath -ine (Join-Path $PgBin 'postgres.exe')) { throw 'Unexpected database listener.' }
}
function Assert-AdminOnlyDirectory([string]$Path) {
    Assert-NotLink $Path
    $rules = (Get-Acl -LiteralPath $Path).GetAccessRules($true,$true,[Security.Principal.SecurityIdentifier])
    foreach ($rule in $rules) {
        if ($rule.AccessControlType -eq 'Allow' -and $rule.IdentityReference.Value -notin @('S-1-5-18','S-1-5-32-544')) {
            throw 'Unexpected backup directory access policy.'
        }
    }
}
function Get-ProtectedBackupRoot {
    $admin = Join-Path $DataRoot 'admin'
    Assert-AdminOnlyDirectory $admin
    $dir = Join-Path $admin 'backups'
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir | Out-Null }
    Assert-AdminOnlyDirectory $dir
    return $dir
}
function Get-BackupFiles([string]$Directory) {
    Assert-NotLink $Directory
    $manifest = Join-Path $Directory 'SHA256SUMS.txt'
    Assert-NotLink $manifest
    $names = @('database.dump','application.env','provision.env','server.json')
    $hasChain = Test-Path -LiteralPath (Join-Path $Directory 'gateway-chain.pem')
    $hasKey = Test-Path -LiteralPath (Join-Path $Directory 'gateway-key.pem')
    if ($hasChain -ne $hasKey) { throw 'Incomplete TLS identity.' }
    if ($hasChain) { $names += @('gateway-chain.pem','gateway-key.pem') }
    $lines = @(Get-Content -LiteralPath $manifest)
    $expected = @($names + 'SHA256SUMS.txt' | Sort-Object)
    $entries = @(Get-ChildItem -LiteralPath $Directory -Force)
    if (Compare-Object $expected @($entries | Select-Object -ExpandProperty Name | Sort-Object)) { throw 'Unexpected backup entries.' }
    if ($lines.Count -ne $names.Count) { throw 'Invalid backup manifest.' }
    foreach ($name in $names) {
        $file = Join-Path $Directory $name
        Assert-NotLink $file
        if (-not (Test-Path -LiteralPath $file -PathType Leaf)) { throw 'Invalid backup file.' }
        $hash = (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash.ToLowerInvariant()
        if (@($lines | Where-Object { $_ -ceq ($hash + '  ' + $name) }).Count -ne 1) { throw 'Backup checksum mismatch.' }
    }
    & (Join-Path $PgBin 'pg_restore.exe') --list (Join-Path $Directory 'database.dump') 2>$null | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'Backup archive is unreadable.' }
    # Reuse transport validation for SAN, certificate/key match and configured LAN policy.
    & $Node (Join-Path $Application 'scripts\windows-validate-transport.js') $Directory ([string]$AppPort) ([string]$DbPort) | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'Backup transport configuration is invalid.' }
}
function Latest-Backup {
    $root = Get-ProtectedBackupRoot
    $entry = Get-ChildItem -LiteralPath $root -Directory | Where-Object Name -match '^backup-[0-9]{14}-[a-f0-9]{32}$' | Sort-Object Name -Descending | Select-Object -First 1
    if (-not $entry) { throw 'No completed backup.' }
    Assert-NotLink $entry.FullName
    return $entry.FullName
}
function Get-BackupPassword {
    if ($PasswordFromStdin) {
        if ($Interactive) { throw 'Choose one password input mode.' }
        $encoded = [Console]::ReadLine()
        if (-not $encoded -or $encoded.Length -gt 1500) { throw 'Password input required.' }
        $bytes = [Convert]::FromBase64String($encoded)
        try {
            if ($bytes.Length -lt 16 -or $bytes.Length -gt 1024 -or [Convert]::ToBase64String($bytes) -cne $encoded) { throw 'Invalid password input.' }
            return $encoded
        } finally { [Array]::Clear($bytes,0,$bytes.Length) }
    }
    if (-not $Interactive) { throw 'Use interactive password or redirected base64 stdin.' }
    $secret = Read-Host 'Passphrase backup (minimal 16 karakter, simpan terpisah)' -AsSecureString
    $ptr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secret)
    try {
        $value = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($ptr)
        if ($value.Length -lt 16) { throw 'Passphrase too short.' }
        $bytes = [Text.Encoding]::UTF8.GetBytes($value)
        try {
            if ($bytes.Length -gt 1024) { throw 'Passphrase too long.' }
            $encoded = [Convert]::ToBase64String($bytes)
        } finally { [Array]::Clear($bytes,0,$bytes.Length) }
    } finally {
        [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($ptr)
        $secret.Dispose()
        $value = $null
    }
    if ($Action -eq 'backup') {
        $repeat = Read-Host 'Ulangi passphrase backup' -AsSecureString
        $ptr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($repeat)
        try {
            $bytes = [Text.Encoding]::UTF8.GetBytes([Runtime.InteropServices.Marshal]::PtrToStringBSTR($ptr))
            try {
                if ([Convert]::ToBase64String($bytes) -cne $encoded) { throw 'Passphrase mismatch.' }
            } finally { [Array]::Clear($bytes,0,$bytes.Length) }
        } finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($ptr); $repeat.Dispose() }
    }
    return $encoded
}
function Invoke-PackageTool([string]$Operation,[string]$Source,[string]$Destination,[string]$Password) {
    $script = Join-Path $Application 'scripts\windows-manager-package.js'
    Invoke-ManagerPackageProcess $Node $script $Operation $Source $Destination $Password
}
function Selected-Backup {
    $selected = $PackageDirectory
    if ($Interactive) { $selected = Read-Host 'Lokasi folder paket backup (kosong = backup terbaru)' }
    if (-not $selected) { return (Latest-Backup) }
    # Explicitly selected local/removable-drive package; no UNC or relative paths.
    if ($selected -notmatch '^[A-Za-z]:\\') { throw 'Local absolute backup directory required.' }
    $item = Get-Item -LiteralPath $selected
    if (-not $item.PSIsContainer) { throw 'Backup package directory required.' }
    Assert-NotLink $item.FullName
    return $item.FullName
}
function Apply-PortableRestoreConfiguration([string]$Pending) {
    $metaPath = Join-Path $Pending 'portable.json'
    $candidate = Join-Path $Pending 'portable.env'
    $commitPath = Join-Path $Pending 'commit.json'
    $destination = Join-Path $DataRoot 'config\application.env'
    if (-not (Test-Path -LiteralPath $metaPath)) {
        if (Test-Path -LiteralPath $candidate) { Assert-NotLink $candidate; Remove-Item -LiteralPath $candidate -Force }
        return
    }
    Assert-NotLink $metaPath
    Assert-NotLink $destination
    $meta = Get-Content -LiteralPath $metaPath -Raw | ConvertFrom-Json
    if ($meta.originalHash -cnotmatch '^[a-f0-9]{64}$' -or $meta.replacementHash -cnotmatch '^[a-f0-9]{64}$' -or $meta.originalHash -ceq $meta.replacementHash) { throw 'Invalid portable journal.' }
    $actual = (Get-FileHash -LiteralPath $destination).Hash.ToLowerInvariant()
    if (Test-Path -LiteralPath $commitPath) {
        Assert-NotLink $commitPath
        $commit = Get-Content -LiteralPath $commitPath -Raw | ConvertFrom-Json
        if ($commit.portable -ne $true) { throw 'Invalid portable commit.' }
        if ($actual -cne $meta.replacementHash) {
            if ($actual -cne $meta.originalHash) { throw 'Destination configuration changed.' }
            Assert-NotLink $candidate
            if ((Get-FileHash -LiteralPath $candidate).Hash.ToLowerInvariant() -cne $meta.replacementHash) { throw 'Portable configuration hash mismatch.' }
            $temp = Join-Path (Split-Path -Parent $destination) ('restore-' + [Guid]::NewGuid().ToString('N') + '.tmp')
            try {
                [IO.File]::WriteAllBytes($temp,[IO.File]::ReadAllBytes($candidate))
                Replace-ConfigurationFile $temp $destination
            } finally { if (Test-Path -LiteralPath $temp) { Assert-NotLink $temp; Remove-Item -LiteralPath $temp -Force } }
        }
        if ((Get-FileHash -LiteralPath $destination).Hash.ToLowerInvariant() -cne $meta.replacementHash) { throw 'Portable configuration not applied.' }
    } elseif ($actual -cne $meta.originalHash) { throw 'Uncommitted restore changed configuration.' }
    if (Test-Path -LiteralPath $candidate) { Assert-NotLink $candidate; Remove-Item -LiteralPath $candidate -Force }
}
function Complete-ActiveRestore {
    $transport = @(& $Node (Join-Path $Application 'scripts\windows-validate-transport.js') (Join-Path $DataRoot 'config') ([string]$AppPort) ([string]$DbPort))
    if ($LASTEXITCODE -ne 0 -or $transport.Count -ne 1) { throw 'Invalid live transport.' }
    $settings = $transport[0] | ConvertFrom-Json
    Assert-RuleScope $settings
    try {
        Set-Service -Name $AppService -StartupType Automatic
        Start-ManagedService $AppService
        $ready = $false
        for ($attempt = 0; $attempt -lt 30; $attempt++) {
            try {
                $request = [Net.HttpWebRequest]::Create($settings.origin + '/ready')
                $request.Proxy = $null
                $request.AllowAutoRedirect = $false
                $request.Timeout = 2000
                $response = $request.GetResponse()
                try {
                    $reader = New-Object IO.StreamReader($response.GetResponseStream())
                    try { $body = $reader.ReadToEnd() | ConvertFrom-Json } finally { $reader.Dispose() }
                    if ([int]$response.StatusCode -eq 200 -and $body.status -ceq 'ready') { $ready = $true; break }
                } finally { $response.Dispose() }
            } catch [Net.WebException] { if ($_.Exception.Response) { $_.Exception.Response.Dispose() } }
            Start-Sleep -Seconds 1
        }
        if (-not $ready) { throw 'Restored application readiness failed.' }
    } catch {
        Set-Service -Name $AppService -StartupType Disabled
        Stop-ManagedService $AppService
        throw
    }
}
function Invoke-BackupTool([string]$Operation,[string]$Directory) {
    $envFile = Join-Path $DataRoot 'admin\provision.env'
    Assert-NotLink $envFile
    $script = Join-Path $Application 'scripts\windows-manager-backup.js'
    & $Node $script $Operation $Directory $PgBin $envFile
    if ($LASTEXITCODE -ne 0) { throw 'Backup or isolated restore failed.' }
}
$exitCode = 1
$lock = $null
$auditDirectory = $null
$auditStarted = $false
$operationId = [Guid]::NewGuid()
try {
    Assert-Admin
    # Do not let inherited Node options or PostgreSQL variables alter privileged helpers.
    Get-ChildItem Env: | Where-Object { $_.Name -match '^(NODE_OPTIONS|NODE_PATH|PG[A-Z0-9_]+|NR_(SUPER|OWNER|RUNTIME)_URL)$' } |
        ForEach-Object { Remove-Item -LiteralPath ('Env:' + $_.Name) }
    if ($ConfirmRestore -and $Action -notin @('restore','restore-portable')) { throw 'Invalid restore confirmation.' }
    if ($Action -in @('restore','restore-portable') -and -not ($Interactive -or $ConfirmRestore)) { throw 'Explicit restore confirmation required.' }
    if (($PasswordFromStdin -or $PackageDirectory) -and $Action -notin @('backup','verify','rehearse','restore','restore-portable')) { throw 'Invalid backup parameters.' }
    if ($PackageDirectory -and $Action -eq 'backup') { throw 'Backup destination is managed locally.' }
    Assert-NotLink $DataRoot
    $config = Join-Path $DataRoot 'config'
    Assert-NotLink $config
    if (-not (Assert-OwnedService $AppService $Wrapper) -or -not (Assert-OwnedService $DbService (Join-Path $PgBin 'pg_ctl.exe'))) { throw 'Managed services not found.' }
    # Fail closed before a privileged action if its start record cannot be written.
    $auditDirectory = Get-ManagerAuditDirectory
    Write-ManagerAudit $auditDirectory $operationId $Action 'started'
    $auditStarted = $true
    if ($Interactive -and $Action -notin @('diagnostics','audit')) {
        Write-Host ('Operasi NusaRiksa: ' + $Action)
        if ((Read-Host 'Ketik LANJUT untuk mengonfirmasi') -cne 'LANJUT') { throw 'Operation cancelled.' }
    }
    $restorePending = Join-Path $DataRoot 'admin\active-restore-pending'
    if ($Action -eq 'audit') {
        # Read-only and usable even while a configuration transaction is pending.
        Read-ManagerAudit $auditDirectory
    } elseif ($Action -in @('network','local','recover')) {
        $configure = Join-Path $PSScriptRoot 'configure-server.ps1'
        if ($Action -eq 'network') {
            if (-not $Interactive) { throw 'Interactive console required.' }
            $json = Read-Host 'Lokasi JSON konfigurasi LAN'
            $cert = Read-Host 'Lokasi sertifikat PEM'
            $key = Read-Host 'Lokasi kunci TLS PEM'
            & $configure -ConfigFile $json -CertificateFile $cert -PrivateKeyFile $key
        } elseif ($Action -eq 'local') { & $configure -Local }
        else { & $configure -Recover }
    } else {
        $lock = Open-ServerConfigurationLock $config
        if (Test-Path -LiteralPath ($AppRoot + '-update-pending')) { throw 'Update recovery pending; rerun updater.' }
        if ((Test-Path -LiteralPath $restorePending) -and $Action -notin @('restore-recover','diagnostics','stop')) { throw 'Restore pending; use restore-recover.' }
        if ($Action -eq 'restore-recover' -and -not (Test-Path -LiteralPath $restorePending)) { throw 'No pending restore.' }
        if (Test-Path -LiteralPath (Join-Path $config 'server-change-pending')) { throw 'Pending server transaction; recover first.' }
        switch ($Action) {
            'start' { Start-ManagedService $DbService; Wait-ManagedDatabase; Start-ManagedService $AppService }
            'stop' { Stop-ManagedService $AppService; Stop-ManagedService $DbService }
            'restart' { Stop-ManagedService $AppService; Stop-ManagedService $DbService; Start-ManagedService $DbService; Wait-ManagedDatabase; Start-ManagedService $AppService }
            'diagnostics' {
                Write-Host ('Mode instalasi: ' + $mode)
                Write-Host ('Application: ' + (ServiceStatus $AppService))
                Write-Host ('Database: ' + (ServiceStatus $DbService))
                $transport = Get-Content -LiteralPath (Join-Path $config 'server.json') -Raw | ConvertFrom-Json
                Write-Host ('Transport: ' + $transport.mode)
                Assert-RuleScope $(if ($transport.mode -eq 'local') { $transport } else {
                    $transport | Add-Member -NotePropertyName port -NotePropertyValue ([Uri]$transport.origin).Port -PassThru
                })
                Write-Host 'Firewall scope: verified'
                foreach ($port in @($AppPort,$DbPort)) {
                    Write-Host ('Listener port ' + $port + ': ' + @(Get-NetTCPConnection -State Listen -LocalPort $port -ErrorAction SilentlyContinue).Count)
                }
            }
            { $_ -in @('restore','restore-portable') } {
                Assert-LocalDatabase
                if ($Action -eq 'restore-portable') {
                    if ((Get-Content -LiteralPath (Join-Path $config 'server.json') -Raw | ConvertFrom-Json).mode -cne 'local') { throw 'Portable restore requires a fresh local destination.' }
                    if (@(Get-ChildItem -LiteralPath (Join-Path $DataRoot 'admin') -Directory | Where-Object Name -match '^active-restore-complete-').Count) { throw 'Destination already used for restore.' }
                    if ($Interactive -and (Read-Host 'Pemulihan lintas instalasi hanya untuk instalasi baru belum bootstrap. Ketik PORTABLE') -cne 'PORTABLE') { throw 'Portable restore cancelled.' }
                }
                if ((ServiceStatus $AppService) -ne 'Running' -or (Get-CimInstance Win32_Service -Filter "Name='$AppService'").StartMode -ne 'Auto') { throw 'Restore requires normal running application.' }
                if ($Interactive -and (Read-Host 'Restore mengganti data aktif. Data setelah backup tidak ikut dipulihkan. Ketik RESTORE') -cne 'RESTORE') { throw 'Restore cancelled.' }
                $password = Get-BackupPassword
                $source = Selected-Backup
                Assert-AdminOnlyDirectory (Join-Path $DataRoot 'admin')
                New-Item -ItemType Directory -Path $restorePending | Out-Null
                Assert-AdminOnlyDirectory $restorePending
                $work = Join-Path $restorePending 'package'
                try {
                    New-Item -ItemType Directory -Path $work | Out-Null
                    Assert-AdminOnlyDirectory $work
                    Invoke-PackageTool 'open' $source $work $password
                    Get-BackupFiles $work
                    if ($Action -eq 'restore') { foreach ($pair in @(@('application.env',(Join-Path $config 'application.env')),@('provision.env',(Join-Path $DataRoot 'admin\provision.env')))) {
                        Assert-NotLink $pair[1]
                        if ((Get-FileHash -LiteralPath (Join-Path $work $pair[0])).Hash -cne (Get-FileHash -LiteralPath $pair[1]).Hash) { throw 'Restore requires matching installation credentials and keys.' }
                    } }
                    # Disable before stopping: reboot or service recovery cannot expose a partial cutover.
                    Set-Service -Name $AppService -StartupType Disabled
                    Stop-ManagedService $AppService
                    Invoke-BackupTool $Action $restorePending
                } finally {
                    $password = $null
                    if (Test-Path -LiteralPath $work) { Assert-AdminOnlyDirectory $work; Remove-Item -LiteralPath $work -Recurse -Force }
                }
                Apply-PortableRestoreConfiguration $restorePending
                Complete-ActiveRestore
                $completed = Join-Path (Split-Path -Parent $restorePending) ('active-restore-complete-' + [Guid]::NewGuid().ToString('N'))
                [IO.Directory]::Move($restorePending,$completed)
                Write-Host 'PASS: active restore completed; previous database retained.'
                if ($Action -eq 'restore-portable') { Write-Host 'PASS: portable restore completed with destination credentials.' }
            }
            'restore-recover' {
                Assert-AdminOnlyDirectory $restorePending
                Set-Service -Name $AppService -StartupType Disabled
                Stop-ManagedService $AppService
                Start-ManagedService $DbService
                Wait-ManagedDatabase
                Assert-LocalDatabase
                Invoke-BackupTool 'restore-recover' $restorePending
                $work = Join-Path $restorePending 'package'
                if (Test-Path -LiteralPath $work) { Assert-AdminOnlyDirectory $work; Remove-Item -LiteralPath $work -Recurse -Force }
                Apply-PortableRestoreConfiguration $restorePending
                Complete-ActiveRestore
                $completed = Join-Path (Split-Path -Parent $restorePending) ('active-restore-complete-' + [Guid]::NewGuid().ToString('N'))
                [IO.Directory]::Move($restorePending,$completed)
                Write-Host 'PASS: interrupted restore resolved.'
            }
            'backup' {
                Assert-LocalDatabase
                $password = Get-BackupPassword
                $root = Get-ProtectedBackupRoot
                $id = (Get-Date -Format yyyyMMddHHmmss) + '-' + [Guid]::NewGuid().ToString('N')
                $work = Join-Path $root ('work-' + $id)
                $sealed = Join-Path $root ('pending-' + $id)
                $final = Join-Path $root ('backup-' + $id)
                try {
                    New-Item -ItemType Directory -Path $work,$sealed | Out-Null
                    Assert-AdminOnlyDirectory $work
                    Assert-AdminOnlyDirectory $sealed
                    $names = @('database.dump','application.env','provision.env','server.json')
                    $sources = @('application.env','server.json','provision.env')
                    $hasChain = Test-Path -LiteralPath (Join-Path $config 'gateway-chain.pem')
                    $hasKey = Test-Path -LiteralPath (Join-Path $config 'gateway-key.pem')
                    if ($hasChain -ne $hasKey) { throw 'Incomplete TLS identity.' }
                    if ($hasChain) {
                        $sources += @('gateway-chain.pem','gateway-key.pem')
                        $names += @('gateway-chain.pem','gateway-key.pem')
                    }
                    foreach ($name in $sources) {
                        $source = if ($name -eq 'provision.env') { Join-Path $DataRoot 'admin\provision.env' } else { Join-Path $config $name }
                        Assert-NotLink $source
                        [IO.File]::WriteAllBytes((Join-Path $work $name),[IO.File]::ReadAllBytes($source))
                    }
                    Invoke-BackupTool 'backup' $work
                    $sums = foreach ($name in $names) {
                        (Get-FileHash -LiteralPath (Join-Path $work $name) -Algorithm SHA256).Hash.ToLowerInvariant() + '  ' + $name
                    }
                    Write-PrivateText (Join-Path $work 'SHA256SUMS.txt') ($sums -join [Environment]::NewLine)
                    Get-BackupFiles $work
                    Invoke-PackageTool 'seal' $work $sealed $password
                    # Verify every tag and the content manifest before publishing a completed backup.
                    Remove-Item -LiteralPath $work -Recurse -Force
                    New-Item -ItemType Directory -Path $work | Out-Null
                    Assert-AdminOnlyDirectory $work
                    Invoke-PackageTool 'open' $sealed $work $password
                    Get-BackupFiles $work
                    Remove-Item -LiteralPath $work -Recurse -Force
                    [IO.Directory]::Move($sealed,$final)
                    Write-Host ('Encrypted backup verified: ' + [IO.Path]::GetFileName($final))
                } finally {
                    $password = $null
                    foreach ($temp in @($work,$sealed)) {
                        if (Test-Path -LiteralPath $temp) { Assert-NotLink $temp; Remove-Item -LiteralPath $temp -Recurse -Force }
                    }
                }
            }
            { $_ -in @('verify','rehearse') } {
                if ($Action -eq 'rehearse') { Assert-LocalDatabase }
                $password = Get-BackupPassword
                $source = Selected-Backup
                $root = Get-ProtectedBackupRoot
                $work = Join-Path $root ('work-' + [Guid]::NewGuid().ToString('N'))
                try {
                    New-Item -ItemType Directory -Path $work | Out-Null
                    Assert-AdminOnlyDirectory $work
                    Invoke-PackageTool 'open' $source $work $password
                    Get-BackupFiles $work
                    if ($Action -eq 'rehearse') { Invoke-BackupTool 'rehearse' $work }
                    Write-Host 'PASS: encrypted backup verified.'
                } finally {
                    $password = $null
                    if (Test-Path -LiteralPath $work) { Assert-NotLink $work; Remove-Item -LiteralPath $work -Recurse -Force }
                }
            }
        }
    }
    $exitCode = 0
    Write-Host 'Operasi selesai.'
} catch {
    # No raw error messages, paths, environment values or database output.
    Write-Host ('Operasi gagal. Tipe: ' + $_.Exception.GetType().Name + '; baris: ' + $_.InvocationInfo.ScriptLineNumber)
} finally {
    if ($lock) { $lock.Dispose() }
    if ($auditStarted) {
        try {
            $outcome = if ($exitCode -eq 0) { 'succeeded' } else { 'failed' }
            Write-ManagerAudit $auditDirectory $operationId $Action $outcome
        } catch {
            $exitCode = 1
            Write-Host 'Pencatatan hasil gagal. Operasi mungkin sudah mengubah sistem; periksa status sebelum mengulang.'
        }
    }
    if ($Interactive) { $null = Read-Host 'Tekan Enter untuk menutup' }
}
exit $exitCode
