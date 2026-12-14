[CmdletBinding()]
param([Parameter(Mandatory=$true)][string]$Payload,
      [Parameter(Mandatory=$true)][string]$PayloadSha256,
      [switch]$TestFailAfterSwap,[switch]$TestInterruptAfterSwap)
. (Join-Path $PSScriptRoot 'common.ps1')
. (Join-Path $PSScriptRoot 'server-firewall.ps1')
Assert-Admin
if (($TestFailAfterSwap -or $TestInterruptAfterSwap) -and ($env:GITHUB_ACTIONS -cne 'true' -or $env:RUNNER_ENVIRONMENT -cne 'github-hosted')) { throw 'Test fixture only.' }
$pending = $AppRoot + '-update-pending'
$config = Join-Path $DataRoot 'config'
$admin = Join-Path $DataRoot 'admin'
$lock = $null
$components = @('application','tools','NusaRiksa.exe','NusaRiksaManager.exe','nusariksa.ico')
$statePath = Join-Path $pending 'state.txt'
function Assert-AdminDirectory([string]$Path) {
    Assert-NotLink $Path
    foreach ($rule in (Get-Acl -LiteralPath $Path).GetAccessRules($true,$true,[Security.Principal.SecurityIdentifier])) {
        if ($rule.AccessControlType -eq 'Allow' -and $rule.IdentityReference.Value -notin @('S-1-5-18','S-1-5-32-544')) { throw 'Unexpected private backup access.' }
    }
}
function Set-UpdateState([string]$State) {
    $temp = Join-Path $pending ('state-' + [Guid]::NewGuid().ToString('N'))
    $stream = [IO.File]::Open($temp,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
    try {
        $bytes = [Text.Encoding]::ASCII.GetBytes($State)
        $stream.Write($bytes,0,$bytes.Length); $stream.Flush($true)
    } finally { $stream.Dispose() }
    if (Test-Path -LiteralPath $statePath) {
        Assert-NotLink $statePath
        [IO.File]::Replace($temp,$statePath,[System.Management.Automation.Language.NullString]::Value)
    } else { [IO.File]::Move($temp,$statePath) }
}
function Stop-UpdateServices {
    # Both services remain disabled across reboot until the transaction resolves.
    foreach ($name in @($AppService,$DbService)) {
        Set-Service -Name $name -StartupType Disabled
        $svc = Get-Service -Name $name
        if ($svc.Status -ne 'Stopped') { Stop-Service -Name $name; $svc.WaitForStatus('Stopped',[TimeSpan]::FromSeconds(60)) }
    }
}
function Start-UpdateServices {
    foreach ($name in @($DbService,$AppService)) {
        Set-Service -Name $name -StartupType Manual
        if ((Get-Service -Name $name).Status -ne 'Running') { Start-Service -Name $name }
    }
    Wait-Ready
}
function Complete-UpdateServices {
    foreach ($name in @($DbService,$AppService)) { Set-Service -Name $name -StartupType Automatic }
}
function Assert-ClosedDesktop {
    if (Get-Process -Name 'NusaRiksa','NusaRiksaManager' -ErrorAction SilentlyContinue) { throw 'Tutup NusaRiksa dan Manager sebelum update.' }
}
function Move-Component([string]$From,[string]$To) {
    Assert-NotLink $From
    if (Test-Path -LiteralPath $To) { throw 'Update component collision.' }
    if (Test-Path -LiteralPath $From -PathType Container) { [IO.Directory]::Move($From,$To) }
    else { [IO.File]::Move($From,$To) }
}
function Assert-DatabaseCompatibility([string]$Root) {
    $script = Join-Path $Root 'application\scripts\windows-reattach-verify.js'
    Assert-NotLink $script
    & $Node $script (Join-Path $admin 'provision.env') (Join-Path $config 'application.env')
    if ($LASTEXITCODE -ne 0) { throw 'Database compatibility verification failed.' }
}
function Expand-VerifiedPayload([string]$Destination) {
    Assert-NotLink $Payload
    if ($PayloadSha256 -cnotmatch '^[a-f0-9]{64}$' -or
        (Get-FileHash -LiteralPath $Payload -Algorithm SHA256).Hash.ToLowerInvariant() -cne $PayloadSha256) { throw 'Update payload checksum mismatch.' }
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $zip = [IO.Compression.ZipFile]::OpenRead($Payload)
    try {
        $entry = $zip.GetEntry('upgrade-payload-manifest.json')
        if (-not $entry -or $entry.Length -gt 2097152) { throw 'Invalid update manifest.' }
        $reader = New-Object IO.StreamReader($entry.Open())
        try { $manifest = $reader.ReadToEnd() | ConvertFrom-Json } finally { $reader.Dispose() }
        if ($manifest.format -ne 1 -or $manifest.kind -cne 'internal-upgrade-payload' -or $manifest.sourceCommit -cnotmatch '^[a-f0-9]{40}$' -or
            $zip.Entries.Count -ne ($manifest.files.Count+1) -or $manifest.files.Count -gt 10000) { throw 'Invalid update manifest identity.' }
        $names = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
        $total = [long]0
        foreach ($file in $manifest.files) {
            $name = [string]$file.name
            if ($name -cnotmatch '^(application/|tools/|NusaRiksa\.exe$|NusaRiksaManager\.exe$|nusariksa\.ico$)' -or
                $name -match '(^/|:|\\|(^|/)\.\.?(/|$)|//|[. ](/|$))' -or -not $names.Add($name) -or
                $file.sha256 -cnotmatch '^[a-f0-9]{64}$') { throw 'Unsafe update member.' }
            $entry = $zip.GetEntry($name)
            if (-not $entry -or $entry.Length -ne $file.size -or $entry.Length -lt 0) { throw 'Invalid update entry.' }
            $total += $entry.Length
            if ($total -gt 536870912) { throw 'Update exceeds extraction budget.' }
            $target = [IO.Path]::GetFullPath((Join-Path $Destination ($name.Replace('/','\'))))
            if (-not $target.StartsWith($Destination+'\',[StringComparison]::OrdinalIgnoreCase) -or $target.Length -ge 240) { throw 'Unsafe update path.' }
            [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($target))
            [IO.Compression.ZipFileExtensions]::ExtractToFile($entry,$target,$false)
            if ((Get-FileHash -LiteralPath $target).Hash.ToLowerInvariant() -cne $file.sha256) { throw 'Extracted update checksum mismatch.' }
        }
    } finally { $zip.Dispose() }
}
function Backup-ColdData {
    # Local ACL-protected physical snapshot. No live database copy, no
    # credentials written to logs, and no automatic destructive restore.
    Assert-AdminDirectory $admin
    if (Test-Path -LiteralPath (Join-Path $DataRoot 'database\postmaster.pid')) { throw 'Database still active.' }
    $target = Join-Path $admin ('upgrade-backup-' + [Guid]::NewGuid().ToString('N'))
    [void][IO.Directory]::CreateDirectory($target)
    Assert-AdminDirectory $target
    $records = New-Object 'System.Collections.Generic.List[object]'
    foreach ($relative in @('database','config','admin\provision.env','installation-status.txt')) {
        $queue = New-Object 'System.Collections.Generic.Stack[string]'
        $queue.Push((Join-Path $DataRoot $relative))
        while ($queue.Count) {
            $source = $queue.Pop()
            Assert-NotLink $source
            $name = $source.Substring($DataRoot.Length+1)
            if ($name -ceq 'config\server-change.lock') { continue }
            $dest = Join-Path $target $name
            $item = Get-Item -LiteralPath $source -Force
            if ($item.PSIsContainer) {
                [void][IO.Directory]::CreateDirectory($dest)
                Assert-AdminDirectory $dest
                foreach ($child in Get-ChildItem -LiteralPath $source -Force) { $queue.Push($child.FullName) }
            } else {
                [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($dest))
                [IO.File]::Copy($source,$dest,$false)
                $copy = [IO.File]::Open($dest,[IO.FileMode]::Open,[IO.FileAccess]::Write,[IO.FileShare]::None)
                try { $copy.Flush($true) } finally { $copy.Dispose() }
                Assert-AdminDirectory $dest
                $hash = (Get-FileHash -LiteralPath $source).Hash
                if ((Get-FileHash -LiteralPath $dest).Hash -cne $hash) { throw 'Backup verification failed.' }
                $records.Add([ordered]@{path=$name;sha256=$hash.ToLowerInvariant();size=$item.Length})
            }
        }
    }
    Write-PrivateText (Join-Path $target 'snapshot.json') (ConvertTo-Json -InputObject @($records.ToArray()) -Depth 4 -Compress)
    # A complete marker is written only after every copied file is verified.
    Write-PrivateText (Join-Path $target 'complete.txt') 'verified'
    return $target
}
function Resolve-InterruptedUpdate {
    Assert-NotLink $pending
    Assert-NotLink $statePath
    $state = Get-Content -LiteralPath $statePath -Raw
    if ($state -ceq 'committed') {
        Start-UpdateServices
        Assert-DatabaseCompatibility $AppRoot
        Complete-UpdateServices
    } elseif ($state -ceq 'prepared') {
        # No services or live components have been changed.
    } elseif ($state -ceq 'maintenance' -or $state -ceq 'swapping' -or $state -ceq 'rolling-back') {
        Assert-ClosedDesktop
        [Console]::WriteLine('NR_PROGRESS:update-rollback')
        Set-UpdateState 'rolling-back'
        Stop-UpdateServices
        $previous = Join-Path $pending 'previous'
        $failed = Join-Path $pending 'failed'
        foreach ($folder in @($previous,$failed)) {
            if (-not (Test-Path -LiteralPath $folder)) { [void][IO.Directory]::CreateDirectory($folder) }
            Assert-NotLink $folder
        }
        foreach ($name in $components) {
            $old = Join-Path $previous $name
            $live = Join-Path $AppRoot $name
            if (Test-Path -LiteralPath $old) {
                if (Test-Path -LiteralPath $live) { Move-Component $live (Join-Path $failed $name) }
                Move-Component $old $live
            }
        }
        Start-UpdateServices
        Assert-DatabaseCompatibility $AppRoot
        Set-UpdateState 'rolled-back'
        Complete-UpdateServices
    } elseif ($state -ceq 'rolled-back') {
        Start-UpdateServices
        Assert-DatabaseCompatibility $AppRoot
        Complete-UpdateServices
    } else { throw 'Unknown update recovery state.' }
    [Console]::WriteLine('NR_PROGRESS:update-finalize')
    # Keep the previous or failed binaries for administrator review.
    $archive = $AppRoot + '-update-history-' + [Guid]::NewGuid().ToString('N')
    [IO.Directory]::Move($pending,$archive)
}
try {
    [Console]::WriteLine('NR_PROGRESS:update-preflight')
    foreach ($path in @($AppRoot,$DataRoot,$admin,$config,$Node)) { Assert-NotLink $path }
    Assert-AdminDirectory $admin
    $mode = Get-Content -LiteralPath (Join-Path $AppRoot 'installation-mode.txt') -Raw
    if ($mode -cnotin @('standalone','server')) { throw 'Only local server or standalone update supported.' }
    $registry = Get-ItemProperty -LiteralPath 'HKLM:\Software\VYNTRIX\NusaRiksa' -Name InstallMode
    if ($registry.InstallMode -cne $mode) { throw 'Installation mode mismatch.' }
    if ($mode -ceq 'server' -and -not (Test-Path -LiteralPath (Join-Path $AppRoot 'NusaRiksa.exe')) -and
        -not (Test-Path -LiteralPath (Join-Path $pending 'previous\NusaRiksa.exe'))) {
        $components = @($components | Where-Object { $_ -cne 'NusaRiksa.exe' })
    }
    if (-not (Assert-OwnedService $AppService $Wrapper) -or -not (Assert-OwnedService $DbService (Join-Path $PgBin 'pg_ctl.exe'))) { throw 'Invalid service ownership.' }
    foreach ($name in @($DbService,$AppService)) {
        if ((Get-CimInstance Win32_Service -Filter "Name='$name'").StartName -cne ("NT SERVICE\"+$name)) { throw 'Unexpected service identity.' }
    }
    Read-InstalledPorts
    $lock = Open-ServerConfigurationLock $config
    foreach ($path in @((Join-Path $admin 'active-restore-pending'),(Join-Path $config 'server-change-pending'))) {
        if (Test-Path -LiteralPath $path) { throw 'Other maintenance transaction pending.' }
    }
    foreach ($name in @('admin\provision.env','config\application.env','config\server.json','database\PG_VERSION','database\pg_tblspc')) { Assert-NotLink (Join-Path $DataRoot $name) }
    if (@(Get-ChildItem -LiteralPath (Join-Path $DataRoot 'database\pg_tblspc') -Force).Count) { throw 'External tablespaces are not supported.' }
    if ((Get-Content -LiteralPath (Join-Path $DataRoot 'database\PG_VERSION') -Raw).Trim() -cne '17') { throw 'Unsupported PostgreSQL major.' }
    Get-ChildItem Env: | Where-Object { $_.Name -match '^(NODE_OPTIONS|NODE_PATH|PG[A-Z0-9_]+|DATABASE_URL|NR_(SUPER|OWNER|RUNTIME)_URL)$' } | ForEach-Object { Remove-Item -LiteralPath ('Env:' + $_.Name) }
    $transport = Get-Content -LiteralPath (Join-Path $config 'server.json') -Raw | ConvertFrom-Json
    if ($transport.mode -cne 'local') { throw 'Return transport to local mode before update.' }
    Assert-RuleScope $transport
    Assert-ClosedDesktop
    if (Test-Path -LiteralPath $pending) {
        try { Resolve-InterruptedUpdate } catch {
            try { Stop-UpdateServices } catch {}
            throw 'Update recovery required. Do not uninstall.'
        }
        Write-Output 'Previous update transaction resolved. Run the updater again if required.'
        exit 21
    }
    foreach ($name in @($DbService,$AppService)) {
        if ((Get-Service $name).Status -ne 'Running' -or (Get-CimInstance Win32_Service -Filter "Name='$name'").StartMode -ne 'Auto') { throw 'Healthy installation required.' }
    }
    Wait-Ready
    # A fixed sibling directory is reserved by the exclusive maintenance lock.
    [void][IO.Directory]::CreateDirectory($pending)
    Assert-NotLink $pending
    Set-UpdateState 'prepared'
    $candidate = Join-Path $pending 'candidate'
    $previous = Join-Path $pending 'previous'
    [void][IO.Directory]::CreateDirectory($candidate)
    [void][IO.Directory]::CreateDirectory($previous)
    try {
        [Console]::WriteLine('NR_PROGRESS:update-extract')
        Expand-VerifiedPayload $candidate
        foreach ($name in $components) { Assert-NotLink (Join-Path $AppRoot $name); Assert-NotLink (Join-Path $candidate $name) }
        [Console]::WriteLine('NR_PROGRESS:update-compatibility')
        # Use the same tested compatibility policy as the Linux unit tests.
        $check = "import {pathToFileURL} from 'node:url'; import {join} from 'node:path'; const [old,next]=process.argv.slice(1); const {inspectUpgradeCompatibility}=await import(pathToFileURL(join(next,'application','scripts','windows-upgrade-policy.js'))); await inspectUpgradeCompatibility(old,next);"
        & $Node '--input-type=module' '-e' $check $AppRoot $candidate
        if ($LASTEXITCODE -ne 0) { throw 'Incompatible update.' }
        Assert-DatabaseCompatibility $candidate
        Set-UpdateState 'maintenance'
        [Console]::WriteLine('NR_PROGRESS:update-stop')
        Stop-UpdateServices
        [Console]::WriteLine('NR_PROGRESS:update-backup')
        $backup = Backup-ColdData
        Write-PrivateText (Join-Path $pending 'backup-id.txt') ([IO.Path]::GetFileName($backup))
        Set-UpdateState 'swapping'
        [Console]::WriteLine('NR_PROGRESS:update-swap')
        foreach ($name in $components) {
            Move-Component (Join-Path $AppRoot $name) (Join-Path $previous $name)
            Move-Component (Join-Path $candidate $name) (Join-Path $AppRoot $name)
        }
        if ($TestInterruptAfterSwap) { exit 22 }
        if ($TestFailAfterSwap) { throw 'Synthetic failure after replacement.' }
        [Console]::WriteLine('NR_PROGRESS:update-verify')
        Start-UpdateServices
        Assert-DatabaseCompatibility $AppRoot
        Set-UpdateState 'committed'
        Resolve-InterruptedUpdate
        Write-Output 'PASS: compatible update committed; data and previous binaries retained.'
    } catch {
        $committed = (Test-Path -LiteralPath $statePath) -and (Get-Content -LiteralPath $statePath -Raw) -ceq 'committed'
        try { Resolve-InterruptedUpdate } catch {
            try { Stop-UpdateServices } catch {}
            throw 'Update recovery required. Do not uninstall. Rerun the updater to recover.'
        }
        if ($committed) { Write-Output 'PASS: committed update finalized during recovery.' }
        else { throw 'Update not applied or rolled back. Existing data retained.' }
    }
} finally { if ($lock) { $lock.Dispose() } }
