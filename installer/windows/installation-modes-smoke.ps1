. (Join-Path $PSScriptRoot 'common.ps1')
Assert-Admin
if ($env:GITHUB_ACTIONS -ne 'true') { throw 'Installation mode smoke requires a disposable CI host.' }
$exe = Join-Path (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path 'dist\NusaRiksa-Setup-x64-evaluation.exe'
$registry = 'HKLM:\Software\VYNTRIX\NusaRiksa'
$baseArgs = '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART'
function Invoke-Setup([string]$ModeArgs,[bool]$ExpectSuccess) {
    $p = Start-Process -FilePath $exe -ArgumentList ($baseArgs + ' ' + $ModeArgs) -Wait -PassThru
    if (($p.ExitCode -eq 0) -ne $ExpectSuccess) { throw "Unexpected setup exit code: $($p.ExitCode) for $ModeArgs" }
}
function Assert-Mode([string]$Mode) {
    if ((Get-Content -LiteralPath (Join-Path $AppRoot 'installation-mode.txt') -Raw) -cne $Mode) { throw 'Incorrect mode marker.' }
    if ((Get-ItemProperty -LiteralPath $registry).InstallMode -cne $Mode) { throw 'Incorrect registry mode.' }
}
function Assert-NoServer {
    foreach ($dir in @('runtime','postgresql','application','services','tools')) {
        if (Test-Path -LiteralPath (Join-Path $AppRoot $dir)) { throw "Client contains server component: $dir" }
    }
    if ((Test-Path -LiteralPath $DataRoot) -or (Get-Service $DbService,$AppService -ErrorAction SilentlyContinue)) { throw 'Unexpected server footprint.' }
    if (Get-NetFirewallRule -Name 'NusaRiksa-LAN-HTTPS' -ErrorAction SilentlyContinue) { throw 'Unexpected firewall rule.' }
}
function Invoke-Uninstall {
    $p = Start-Process -FilePath (Join-Path $AppRoot 'unins000.exe') -ArgumentList $baseArgs -Wait -PassThru
    if ($p.ExitCode -ne 0) { throw 'Uninstall failed.' }
    # Inno may finish removing its own executable via a temporary process.
    # Keep the strict directory assertion, with a bounded wait and diagnostics.
    for ($attempt = 0; $attempt -lt 30 -and (Test-Path -LiteralPath $AppRoot); $attempt++) {
        Start-Sleep -Seconds 1
    }
    if (Test-Path -LiteralPath $AppRoot) {
        Assert-NotLink $AppRoot
        # Only report relative names; never read contents or log credentials.
        Get-ChildItem -LiteralPath $AppRoot -Force -Recurse |
            Select-Object -First 40 |
            ForEach-Object { Write-Output ('Remaining program entry: ' + $_.FullName.Substring($AppRoot.Length + 1)) }
        throw 'Program directory remains.'
    }
    if (Test-Path -LiteralPath $registry) {
        if ((Get-Item -LiteralPath $registry).GetValueNames() -contains 'InstallMode') { throw 'Installation mode registry remains.' }
    }
}
if ((Test-Path -LiteralPath $AppRoot) -or (Test-Path -LiteralPath $DataRoot) -or
    (Get-Service $DbService,$AppService -ErrorAction SilentlyContinue) -or
    (Get-NetFirewallRule -Name 'NusaRiksa-LAN-HTTPS' -ErrorAction SilentlyContinue)) { throw 'Host is not disposable.' }
Invoke-Setup '/MODE=invalid' $false
Invoke-Setup '/MODE=client' $true
Assert-Mode 'client'
Assert-NoServer
if (-not (Test-Path -LiteralPath (Join-Path $AppRoot 'NusaRiksa.exe') -PathType Leaf)) { throw 'Client desktop missing.' }
$built = Join-Path (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path 'desktop\target\x86_64-pc-windows-msvc\release\NusaRiksa.exe'
if ((Get-FileHash -LiteralPath $built).Hash -ne (Get-FileHash -LiteralPath (Join-Path $AppRoot 'NusaRiksa.exe')).Hash) { throw 'Client desktop differs from build.' }
Invoke-Setup '/MODE=server' $false
Assert-Mode 'client'
Assert-NoServer
Invoke-Uninstall
Assert-NoServer
Write-Output 'PASS: client components, mode collision and uninstall.'
Invoke-Setup '/MODE=server' $true
Assert-Mode 'server'
if (Test-Path -LiteralPath (Join-Path $AppRoot 'NusaRiksa.exe')) { throw 'Headless server contains desktop.' }
foreach ($name in @($DbService,$AppService)) {
    if ((Get-Service -Name $name -ErrorAction Stop).Status -ne 'Running') { throw 'Server service is not running.' }
}
Wait-Ready
$generatedConfig = [IO.Path]::ChangeExtension($Wrapper,'.xml')
if (-not (Test-Path -LiteralPath $generatedConfig -PathType Leaf)) { throw 'Generated WinSW configuration missing.' }
$keys = Join-Path $DataRoot 'config\application.env'
$server = Join-Path $DataRoot 'config\server.json'
if ((Get-Content -LiteralPath $server -Raw) -cne '{"mode":"local"}') { throw 'Server opened network without explicit configuration.' }
$before = (Get-FileHash -LiteralPath $keys).Hash
$serverBefore = (Get-FileHash -LiteralPath $server).Hash
Invoke-Setup '/MODE=client' $false
Assert-Mode 'server'
Invoke-Uninstall
if (Test-Path -LiteralPath $generatedConfig) { throw 'Generated service configuration remains after uninstall.' }
if (Get-Service $DbService,$AppService -ErrorAction SilentlyContinue) { throw 'Server services remain.' }
if (-not (Test-Path -LiteralPath (Join-Path $DataRoot 'database\PG_VERSION')) -or
    (Get-FileHash -LiteralPath $keys).Hash -ne $before -or
    (Get-FileHash -LiteralPath $server).Hash -ne $serverBefore) { throw 'Server data changed during uninstall.' }
Invoke-Setup '/MODE=standalone' $false
if ((Get-FileHash -LiteralPath $keys).Hash -ne $before) { throw 'Retained data changed on blocked install.' }
Write-Output 'PASS: headless server, collision and preserved data.'
# This directory was created by this smoke on a disposable runner, not by a user.
Assert-NotLink $DataRoot
Remove-Item -LiteralPath $DataRoot -Recurse -Force
if (Test-Path -LiteralPath $DataRoot) { throw 'Synthetic server fixture cleanup failed.' }
