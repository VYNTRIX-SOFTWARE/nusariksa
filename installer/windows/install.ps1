[CmdletBinding()]
param([switch]$Reattach,[switch]$Repair)
if ($Repair) { $Reattach = $true }
. (Join-Path $PSScriptRoot 'common.ps1')
. (Join-Path $PSScriptRoot 'server-firewall.ps1')
Assert-Admin
Assert-NotLink $AppRoot
if (Get-Service $DbService,$AppService -ErrorAction SilentlyContinue) { throw 'Managed service collision.' }
if ($Reattach) {
    Assert-NotLink $DataRoot
    $modeMarker = Join-Path $AppRoot 'installation-mode.txt'
    Assert-NotLink $modeMarker
    $mode = Get-Content -LiteralPath $modeMarker -Raw
    Assert-RetainedDataIdentity $mode -AllowIncomplete:$Repair
    Assert-RuleScope ([pscustomobject]@{mode='local'})
} elseif (Test-Path -LiteralPath $DataRoot) {
    throw 'Instalasi atau data sebelumnya ditemukan; instalasi baru tidak diizinkan.'
}
if ($Reattach) {
    Read-InstalledPorts
    foreach ($port in @($DbPort,$AppPort)) {
        if (-not (Test-LocalPortAvailable $port)) { throw "Port instalasi lama $port sudah digunakan; data dipertahankan." }
    }
} else {
    $DbPort = Find-LocalPort 55432 55531
    $AppPort = Find-LocalPort 3000 3099
}
Write-Output "Port lokal: aplikasi $AppPort, database $DbPort."
$createdDb = $false
$createdApp = $false
$pwFile = $null
$temporarySid = $null
$stage = 'create-data-directory'
$reattachLock = $null
$journal = Join-Path $DataRoot 'installation-status.txt'
function Set-InstallStage([string]$Name) {
    $script:stage = $Name
    [IO.File]::AppendAllText($journal,$Name + [Environment]::NewLine)
    [Console]::WriteLine('NR_PROGRESS:' + $Name)
}
try {
    if ($Reattach) {
        $data = Join-Path $DataRoot 'database'
        $config = Join-Path $DataRoot 'config'
        $admin = Join-Path $DataRoot 'admin'
        $logs = Join-Path $DataRoot 'logs'
        $reattachLock = Open-ServerConfigurationLock $config
        Assert-RetainedDataIdentity $mode -AllowIncomplete:$Repair
        Set-InstallStage 'reattach-retained-data'
    } else {
    New-Item -ItemType Directory -Path $DataRoot -ErrorAction Stop | Out-Null
    Assert-NotLink $DataRoot
    Invoke-Checked 'icacls.exe' @($DataRoot,'/inheritance:r','/grant:r','*S-1-5-18:(OI)(CI)F','*S-1-5-32-544:(OI)(CI)F') | Out-Null
    Set-InstallStage 'acl-secured'
    # PostgreSQL initdb strips Administrators from its process token on Windows.
    # Give only the installing identity temporary access, never Users/Everyone.
    $installerSid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    if ($installerSid -ne 'S-1-5-18' -and $installerSid -ne 'S-1-5-32-544') {
        $temporarySid = '*' + $installerSid
        Grant-Path $DataRoot $temporarySid '(OI)(CI)F'
    }
    $data = Join-Path $DataRoot 'database'
    $config = Join-Path $DataRoot 'config'
    $admin = Join-Path $DataRoot 'admin'
    $logs = Join-Path $DataRoot 'logs'
    New-Item -ItemType Directory -Path $data,$config,$admin,$logs | Out-Null
    $postgresPassword = New-Random 32
    $ownerPassword = New-Random 32
    $runtimePassword = New-Random 32
    $evidence = New-Random 32
    $mfa = New-Random 32 -Base64
    $pwFile = Join-Path $admin 'init-password'
    Write-PrivateText $pwFile ($postgresPassword + [Environment]::NewLine)
    Set-InstallStage 'initdb'
    Invoke-Checked (Join-Path $PgBin 'initdb.exe') @('-D',$data,'--username=postgres','--encoding=UTF8','--locale=C','--auth=scram-sha-256',("--pwfile=" + $pwFile)) | Out-Null
    Remove-Item -LiteralPath $pwFile -Force
    $pwFile = $null
    if ($temporarySid) {
        Invoke-Checked 'icacls.exe' @($DataRoot,'/remove:g',$temporarySid,'/T') | Out-Null
        $temporarySid = $null
    }
    Set-InstallStage 'configure-database'
    Add-Content -LiteralPath (Join-Path $data 'postgresql.conf') -Encoding Ascii -Value @("listen_addresses = '127.0.0.1'","port = $DbPort","password_encryption = 'scram-sha-256'","log_statement = 'none'")
    Write-PrivateText (Join-Path $data 'pg_hba.conf') ('host all all 127.0.0.1/32 scram-sha-256' + [Environment]::NewLine)
    }
    Set-InstallStage 'register-database-service'
    Invoke-Checked (Join-Path $PgBin 'pg_ctl.exe') @('register','-N',$DbService,'-D',$data,'-S','auto') | Out-Null
    $createdDb = $true
    Invoke-Checked 'sc.exe' @('config',$DbService,'obj=',("NT SERVICE\" + $DbService)) | Out-Null
    Invoke-Checked 'sc.exe' @('sidtype',$DbService,'unrestricted') | Out-Null
    Grant-Path $DataRoot ("NT SERVICE\" + $DbService) '(RX)'
    Invoke-Checked 'icacls.exe' @($data,'/grant:r',("NT SERVICE\" + $DbService + ':(OI)(CI)M'),'/T') | Out-Null
    Set-InstallStage 'start-database-service'
    Start-Service -Name $DbService
    $ready = $false
    for ($i = 0; $i -lt 30; $i++) {
        & (Join-Path $PgBin 'pg_isready.exe') -h 127.0.0.1 -p $DbPort -q
        if ($LASTEXITCODE -eq 0) { $ready = $true; break }
        Start-Sleep -Seconds 1
    }
    if (-not $ready) { throw 'Database belum siap.' }
    # Verify that the database ready probe is the dedicated local listener.
    $listeners = @(Get-NetTCPConnection -State Listen -LocalPort $DbPort -ErrorAction SilentlyContinue)
    if ($listeners.Count -ne 1 -or $listeners[0].LocalAddress -ne '127.0.0.1') { throw 'Database listener is not local.' }
    $listenerProcess = Get-CimInstance Win32_Process -Filter ('ProcessId=' + $listeners[0].OwningProcess)
    if (-not $listenerProcess -or $listenerProcess.ExecutablePath -ine (Join-Path $PgBin 'postgres.exe')) { throw 'Unexpected database listener.' }
    Get-ChildItem Env: | Where-Object { $_.Name -match '^(NODE_OPTIONS|NODE_PATH|PG[A-Z0-9_]+|NR_(SUPER|OWNER|RUNTIME)_URL)$' } |
        ForEach-Object { Remove-Item -LiteralPath ('Env:' + $_.Name) }
    $adminEnv = Join-Path $admin 'provision.env'
    if ($Reattach) {
        Set-InstallStage 'verify-retained-schema'
        $appEnv = Join-Path $config 'application.env'
        Get-ChildItem Env: | Where-Object { $_.Name -match '^(NODE_OPTIONS|NODE_PATH|PG[A-Z0-9_]+|NR_(SUPER|OWNER|RUNTIME)_URL)$' } |
            ForEach-Object { Remove-Item -LiteralPath ('Env:' + $_.Name) }
        & $Node (Join-Path $Application 'scripts\windows-reattach-verify.js') $adminEnv $appEnv
        if ($LASTEXITCODE -ne 0) { throw 'Retained database is not compatible.' }
    } else {
    Set-InstallStage 'provision-database'
    $superUrl = "postgresql://postgres:$postgresPassword@127.0.0.1:$DbPort/postgres"
    $ownerUrl = "postgresql://nusariksa_owner:$ownerPassword@127.0.0.1:$DbPort/nusariksa"
    $runtimeUrl = "postgresql://nusariksa_app:$runtimePassword@127.0.0.1:$DbPort/nusariksa"
    Write-PrivateText $adminEnv (@("NR_SUPER_URL=$superUrl","NR_OWNER_URL=$ownerUrl","NR_RUNTIME_URL=$runtimeUrl") -join [Environment]::NewLine)
    $result = & $Node "--env-file=$adminEnv" (Join-Path $Application 'scripts\windows-provision-db.js') 2>&1
    $provisionExit = $LASTEXITCODE
    foreach ($line in @($result)) {
        $safe = $line.ToString()
        if ($safe -match '^\{"status":"FAIL","stage":"[a-z-]+","code":"[A-Z0-9]+"\}$' -or $safe -match '^\{"status":"PASS","postgresMajor":17,"migrations":[0-9]+\}$') {
            [IO.File]::AppendAllText($journal,($safe + [Environment]::NewLine))
        }
    }
    if ($provisionExit -ne 0) { throw 'Database provisioning failed.' }
    Set-InstallStage 'configure-application'
    Write-PrivateText (Join-Path $config 'server.json') '{"mode":"local"}'
    $appEnv = Join-Path $config 'application.env'
    $keyring = '{"v1":"' + $evidence + '"}'
    Write-PrivateText $appEnv (@("DATABASE_URL=$runtimeUrl","APP_ORIGIN=http://localhost:$AppPort","PORT=$AppPort",("EVIDENCE_KEYRING='" + $keyring + "'"),'EVIDENCE_ACTIVE_KEY_ID=v1',"MFA_ENCRYPTION_KEY=$mfa") -join [Environment]::NewLine)
    }
    # The non-secret desktop origin is protected by Program Files ACL.
    $portMarker = Join-Path $AppRoot 'local-port.txt'
    if (Test-Path -LiteralPath $portMarker) { Assert-NotLink $portMarker }
    Write-PrivateText $portMarker ([string]$AppPort)
    $exeXml = [Security.SecurityElement]::Escape($Node)
    $argsXml = [Security.SecurityElement]::Escape(('"' + (Join-Path $Application 'scripts\windows-application.js') + '"'))
    $workXml = [Security.SecurityElement]::Escape($Application)
    $logXml = [Security.SecurityElement]::Escape($logs)
    $xml = @"
<service>
  <id>$AppService</id><name>NusaRiksa Application</name>
  <description>Layanan aplikasi NusaRiksa</description>
  <executable>$exeXml</executable><arguments>$argsXml</arguments>
  <workingdirectory>$workXml</workingdirectory>
  <env name="NODE_OPTIONS" value=""/>
  <env name="NODE_PATH" value=""/>
  <logpath>$logXml</logpath><log mode="roll"/>
  <depend>$DbService</depend><startmode>Automatic</startmode>
  <stoptimeout>20sec</stoptimeout>
</service>
"@
    Write-PrivateText ([IO.Path]::ChangeExtension($Wrapper,'.xml')) $xml
    Set-InstallStage 'register-application-service'
    Invoke-Checked $Wrapper @('install') | Out-Null
    $createdApp = $true
    Invoke-Checked 'sc.exe' @('config',$AppService,'obj=',("NT SERVICE\" + $AppService)) | Out-Null
    Invoke-Checked 'sc.exe' @('sidtype',$AppService,'unrestricted') | Out-Null
    Grant-Path $DataRoot ("NT SERVICE\" + $AppService) '(RX)'
    Grant-Path $config ("NT SERVICE\" + $AppService) '(OI)(CI)RX'
    Grant-Path $logs ("NT SERVICE\" + $AppService) '(OI)(CI)M'
    Set-InstallStage 'start-application-service'
    Start-Service -Name $AppService
    Set-InstallStage 'application-readiness'
    Wait-Ready
    Set-InstallStage 'complete'
    if ($Reattach) {
        $marker = Join-Path $admin 'retained-installation.json'
        Assert-NotLink $marker
        Remove-Item -LiteralPath $marker -Force
        Write-Output 'PASS: retained installation reattached without migration.'
        if ($Repair) { Write-Output 'PASS: failed installation repaired without migration or data reset.' }
    }
    Write-Output 'NusaRiksa: database dan layanan siap.'
} catch {
    # Only fixed stage labels and exception types; never raw SQL, env or credentials.
    if (Test-Path -LiteralPath $journal) {
        [IO.File]::AppendAllText($journal,('FAILED ' + $stage + ' ' + $_.Exception.GetType().Name + [Environment]::NewLine))
        if ($stage -eq 'application-readiness' -and $_.Exception.Message -cmatch '^Aplikasi belum siap\. Readiness: (no-response|[0-9]{3}|[A-Za-z]{1,40})$') {
            [IO.File]::AppendAllText($journal,('READINESS ' + $Matches[1] + [Environment]::NewLine))
        }
    }
    if ($createdApp) { try { Remove-OwnedService $AppService $Wrapper } catch { Write-Warning 'Layanan aplikasi perlu diperiksa.' } }
    if ($createdDb) { try { Remove-OwnedService $DbService (Join-Path $PgBin 'pg_ctl.exe') } catch { Write-Warning 'Layanan database perlu diperiksa.' } }
    throw ('Instalasi gagal pada tahap ' + $stage + '. Data dipertahankan; periksa installation-status.txt.')
} finally {
    if ($reattachLock) { $reattachLock.Dispose() }
    if ($pwFile -and (Test-Path -LiteralPath $pwFile)) { Remove-Item -LiteralPath $pwFile -Force }
    if ($temporarySid -and (Test-Path -LiteralPath $DataRoot)) {
        Invoke-Checked 'icacls.exe' @($DataRoot,'/remove:g',$temporarySid,'/T') | Out-Null
    }
}
