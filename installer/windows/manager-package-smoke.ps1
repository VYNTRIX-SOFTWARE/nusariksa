[CmdletBinding()]
param([Parameter(Mandatory=$true)][string]$NodeExecutable,[Parameter(Mandatory=$true)][string]$ApplicationRoot)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'manager-package-process.ps1')
$node = (Resolve-Path -LiteralPath $NodeExecutable).Path
$application = (Resolve-Path -LiteralPath $ApplicationRoot).Path
$script = Join-Path $application 'scripts\windows-manager-package.js'
$test = Join-Path $application 'apps\api\src\manager-backup-package.test.js'
& $node --test $test
if ($LASTEXITCODE -ne 0) { throw 'Backup package unit tests failed.' }
$fixture = Join-Path ([IO.Path]::GetTempPath()) ('nr package smoke ' + [Guid]::NewGuid().ToString('N'))
$plain = Join-Path $fixture 'plain'
$encrypted = Join-Path $fixture 'encrypted'
$restored = Join-Path $fixture 'restored'
$original = [Console]::InputEncoding
try {
    New-Item -ItemType Directory -Path $plain,$encrypted,$restored | Out-Null
    $names = @('SHA256SUMS.txt','application.env','database.dump','provision.env','server.json')
    foreach ($name in $names) { [IO.File]::WriteAllText((Join-Path $plain $name),'synthetic fixture') }
    $syntheticPassword = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes('synthetic test passphrase only'))
    # Reproduce the .NET Framework preamble condition, then exercise the
    # same helper used by the installed Manager. No real secret is involved.
    [Console]::InputEncoding = [Text.UTF8Encoding]::new($true)
    if ([Console]::InputEncoding.GetPreamble().Length -ne 3) { throw 'UTF-8 BOM fixture not established.' }
    Invoke-ManagerPackageProcess $node $script 'seal' $plain $encrypted $syntheticPassword
    if ([Console]::InputEncoding.CodePage -ne 65001 -or [Console]::InputEncoding.GetPreamble().Length -ne 3) { throw 'Console input encoding was not restored.' }
    Invoke-ManagerPackageProcess $node $script 'open' $encrypted $restored $syntheticPassword
    if ([Console]::InputEncoding.CodePage -ne 65001 -or [Console]::InputEncoding.GetPreamble().Length -ne 3) { throw 'Console input encoding was not restored.' }
    foreach ($name in $names) {
        if ((Get-FileHash -LiteralPath (Join-Path $plain $name)).Hash -ne (Get-FileHash -LiteralPath (Join-Path $restored $name)).Hash) { throw 'Package process fixture differs.' }
    }
    Write-Output 'PASS: Windows package process round trip under UTF-8 BOM console.'
} finally {
    [Console]::InputEncoding = $original
    if (Test-Path -LiteralPath $fixture) { Remove-Item -LiteralPath $fixture -Recurse -Force }
}
