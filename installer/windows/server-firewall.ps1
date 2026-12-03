# Dot-source after common.ps1. Only this product's specifically identified rule is changed.
$RuleName = 'NusaRiksa-LAN-HTTPS'
$RuleGroup = 'NusaRiksa'
$RuleDescription = 'NusaRiksa application HTTPS scoped inbound rule'
function Open-ServerConfigurationLock([string]$Directory) {
    Assert-NotLink $Directory
    $lockPath = Join-Path $Directory 'server-change.lock'
    if (Test-Path -LiteralPath $lockPath) { Assert-NotLink $lockPath }
    try {
        return [IO.File]::Open($lockPath,[IO.FileMode]::OpenOrCreate,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None)
    } catch { throw 'Konfigurasi atau uninstall sedang dijalankan; akses eksklusif diperlukan.' }
}
function Get-OwnedRule {
    $rules = @(Get-NetFirewallRule -PolicyStore PersistentStore -ErrorAction Stop | Where-Object Name -ieq $RuleName)
    if ($rules.Count -gt 1) { throw 'Nama aturan firewall ambigu.' }
    if ($rules.Count -eq 0) { return $null }
    $rule = $rules[0]
    $program = $rule | Get-NetFirewallApplicationFilter
    if ($rule.Name -cne $RuleName -or $rule.Group -cne $RuleGroup -or $rule.Description -cne $RuleDescription -or
        $rule.Direction -ne 'Inbound' -or $rule.Action -ne 'Allow' -or $program.Program -ine $Node) {
        throw 'Nama aturan firewall sudah dipakai oleh aturan yang bukan milik NusaRiksa.'
    }
    return $rule
}
function Remove-OwnedRule {
    $rule = Get-OwnedRule
    if ($rule) { $rule | Remove-NetFirewallRule -ErrorAction Stop }
}
function Normalize-Network([string]$Value) {
    # Windows may report a host as an IP rather than /32, or a dotted subnet mask.
    $parts = $Value.Split('/')
    if ($parts.Count -eq 1) { return ($Value + '/32') }
    if ($parts.Count -ne 2) { throw 'Invalid firewall network.' }
    if ($parts[1] -match '^[0-9]+$') { return ($parts[0] + '/' + [int]$parts[1]) }
    $mask = [Net.IPAddress]::Parse($parts[1]).GetAddressBytes()
    if ($mask.Count -ne 4) { throw 'Invalid firewall mask.' }
    $bits = -join ($mask | ForEach-Object { [Convert]::ToString($_,2).PadLeft(8,'0') })
    if ($bits -notmatch '^1*0*$') { throw 'Invalid firewall mask.' }
    return ($parts[0] + '/' + ($bits.TrimEnd('0').Length))
}
function Assert-RuleScope($Config) {
    $rule = Get-OwnedRule
    if ($Config.mode -eq 'local') {
        if ($rule) { throw 'Aturan LAN tidak diharapkan dalam mode lokal.' }
        return
    }
    if (-not $rule) { throw 'Aturan firewall LAN tidak ditemukan.' }
    $address = $rule | Get-NetFirewallAddressFilter
    $port = $rule | Get-NetFirewallPortFilter
    $profiles = @(([string]$rule.Profile).Split(',') | ForEach-Object { $_.Trim() } | Sort-Object)
    $expected = @($Config.clientNetworks | ForEach-Object { Normalize-Network $_ } | Sort-Object)
    $actual = @($address.RemoteAddress | ForEach-Object { Normalize-Network $_ } | Sort-Object)
    if ($rule.Enabled -ne 'True' -or $rule.EdgeTraversalPolicy -ne 'Block' -or
        (Compare-Object @('Domain','Private') $profiles) -or
        @($address.LocalAddress).Count -ne 1 -or
        (Normalize-Network ([string](@($address.LocalAddress)[0]))) -ne ($Config.bindAddress + '/32') -or
        ([string]$port.Protocol -notin @('TCP','6')) -or [string]$port.LocalPort -ne [string]$Config.port -or
        (Compare-Object $expected $actual)) { throw 'Lingkup aturan firewall tidak sesuai.' }
}
function Add-OwnedRule($Config) {
    if ($Config.mode -eq 'local') { return }
    if (Get-OwnedRule) { throw 'Aturan LAN sudah ada.' }
    foreach ($profile in @('Domain','Private')) {
        if ((Get-NetFirewallProfile -PolicyStore ActiveStore -Name $profile).Enabled -ne 'True') {
            throw 'Firewall Domain/Private harus aktif.'
        }
    }
    New-NetFirewallRule -PolicyStore PersistentStore -Name $RuleName -DisplayName 'NusaRiksa HTTPS LAN' -Group $RuleGroup -Description $RuleDescription -Enabled True -Direction Inbound -Action Allow -Profile Domain,Private -Protocol TCP -LocalAddress $Config.bindAddress -LocalPort $Config.port -RemoteAddress @($Config.clientNetworks) -Program $Node -EdgeTraversalPolicy Block | Out-Null
    Assert-RuleScope $Config
}
