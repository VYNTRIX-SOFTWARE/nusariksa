# Local administrative journal. Only fixed operation/result values and Windows
# SID are recorded. This is not a tamper-proof or remote audit service.
function Get-ManagerAuditDirectory {
    $admin = Join-Path $DataRoot 'admin'
    Assert-AdminOnlyDirectory $admin
    $dir = Join-Path $admin 'manager-audit'
    if (-not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }
    Assert-AdminOnlyDirectory $dir
    return $dir
}
function Write-ManagerAudit([string]$Directory,[Guid]$OperationId,
    [ValidateSet('start','stop','restart','network','local','recover','backup','verify','diagnostics','rehearse','audit','restore','restore-recover','restore-portable')][string]$Action,
    [ValidateSet('started','succeeded','failed')][string]$Result) {
    Assert-Admin
    Assert-AdminOnlyDirectory $Directory
    $sid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    if ($sid -notmatch '^S-[0-9]+(-[0-9]+)+$') { throw 'Invalid audit actor.' }
    $now = [DateTime]::UtcNow
    $record = [ordered]@{
        version=1; utc=$now.ToString('o'); operation=$OperationId.ToString('N')
        actorSid=$sid; action=$Action; result=$Result
    }
    $name = $now.ToString('yyyyMMddHHmmssfffffff') + '-' + $OperationId.ToString('N') + '-' + $Result + '.json'
    $target = Join-Path $Directory $name
    $temp = Join-Path $Directory ('pending-' + [Guid]::NewGuid().ToString('N'))
    $bytes = [Text.Encoding]::UTF8.GetBytes((ConvertTo-Json -InputObject $record -Compress))
    $stream = [IO.File]::Open($temp,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
    try { $stream.Write($bytes,0,$bytes.Length); $stream.Flush($true) } finally { $stream.Dispose() }
    [IO.File]::Move($temp,$target)
}
function Read-ManagerAudit([string]$Directory) {
    Assert-Admin
    Assert-AdminOnlyDirectory $Directory
    $entries = @(Get-ChildItem -LiteralPath $Directory -File -Force |
        Where-Object { $_.Name -cmatch '^[0-9]{21}-[a-f0-9]{32}-(started|succeeded|failed)\.json$' } |
        Sort-Object Name -Descending | Select-Object -First 100)
    foreach ($entry in $entries) {
        Assert-NotLink $entry.FullName
        if ($entry.Length -lt 1 -or $entry.Length -gt 2048) { throw 'Invalid audit record size.' }
        $record = Get-Content -LiteralPath $entry.FullName -Raw | ConvertFrom-Json
        $names = @($record.PSObject.Properties.Name | Sort-Object)
        if (Compare-Object @('action','actorSid','operation','result','utc','version') $names -CaseSensitive) { throw 'Invalid audit record schema.' }
        if ($record.version -ne 1 -or $record.operation -cnotmatch '^[a-f0-9]{32}$' -or
            $record.actorSid -cnotmatch '^S-[0-9]+(-[0-9]+)+$' -or
            $record.utc -cnotmatch '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}\.[0-9]{7}Z$' -or
            $record.action -cnotin @('start','stop','restart','network','local','recover','backup','verify','diagnostics','rehearse','audit','restore','restore-recover','restore-portable') -or
            $record.result -cnotin @('started','succeeded','failed')) { throw 'Invalid audit record value.' }
        $time = [DateTime]::ParseExact($record.utc,'o',[Globalization.CultureInfo]::InvariantCulture,[Globalization.DateTimeStyles]::RoundtripKind)
        $expected = $time.ToString('yyyyMMddHHmmssfffffff') + '-' + $record.operation + '-' + $record.result + '.json'
        if ($entry.Name -cne $expected) { throw 'Audit record filename mismatch.' }
        Write-Output ($record.utc + ' | ' + $record.action + ' | ' + $record.result + ' | ' + $record.actorSid + ' | ' + $record.operation)
    }
}
