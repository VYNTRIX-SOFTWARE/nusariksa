[CmdletBinding()]
param([Parameter(Mandatory=$true)][string]$ArtifactDirectory,[switch]$Independent,
    [string]$ExpectedHead,[string]$ExpectedTree,[string]$ExpectedInstallerSha256,[string]$ExpectedManifestSha256)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$root = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$dir = (Resolve-Path -LiteralPath $ArtifactDirectory).Path
$names = @('NusaRiksa-Setup-x64-evaluation.exe','NusaRiksa-source.zip','NusaRiksa-sbom.cdx.json')
if ($Independent) {
    if ($ExpectedHead -cnotmatch '^[a-f0-9]{40}$' -or $ExpectedTree -cnotmatch '^[a-f0-9]{40}$' -or
        $ExpectedInstallerSha256 -cnotmatch '^[a-f0-9]{64}$' -or $ExpectedManifestSha256 -cnotmatch '^[a-f0-9]{64}$') { throw 'Independent expected identity required.' }
    if ((Get-FileHash -LiteralPath (Join-Path $dir 'SHA256SUMS.txt')).Hash.ToLowerInvariant() -cne $ExpectedManifestSha256) { throw 'Manifest differs from build identity.' }
}
$expected = @($names + 'SHA256SUMS.txt' | Sort-Object)
$entries = @(Get-ChildItem -LiteralPath $dir -Force)
if (@($entries | Where-Object { $_.PSIsContainer -or ($_.Attributes -band [IO.FileAttributes]::ReparsePoint) }).Count) { throw 'Unexpected artifact directory or link.' }
$actual = @($entries | Select-Object -ExpandProperty Name | Sort-Object)
if (Compare-Object $expected $actual -CaseSensitive) { throw 'Unexpected artifact file list.' }
$lines = @(Get-Content -LiteralPath (Join-Path $dir 'SHA256SUMS.txt'))
if ($lines.Count -ne $names.Count) { throw 'Unexpected checksum manifest.' }
foreach ($name in $names) {
    $matchesForName = @($lines | Where-Object { $_ -cmatch ('^[a-f0-9]{64}  ' + [regex]::Escape($name) + '$') })
    if ($matchesForName.Count -ne 1) { throw 'Missing or duplicate checksum.' }
    $file = Join-Path $dir $name
    $hash = (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($hash -cne $matchesForName[0].Substring(0,64)) { throw ('Artifact checksum mismatch: ' + $name) }
    if ($Independent) {
        if ($name -eq $names[0] -and $hash -cne $ExpectedInstallerSha256) { throw 'Installer differs from tested build identity.' }
    } else {
        $built = Join-Path (Join-Path $root 'dist') $name
        if ($hash -cne (Get-FileHash -LiteralPath $built -Algorithm SHA256).Hash.ToLowerInvariant()) { throw ('Downloaded artifact differs from tested build: ' + $name) }
    }
    Write-Output ('PASS: ' + $name + ' SHA256=' + $hash + ' bytes=' + (Get-Item -LiteralPath $file).Length)
}
$stream = [IO.File]::OpenRead((Join-Path $dir $names[0]))
$reader = New-Object IO.BinaryReader($stream)
try {
    if ($stream.Length -lt 1024 -or $reader.ReadUInt16() -ne 0x5a4d) { throw 'Installer is not a PE executable.' }
    $stream.Position = 60
    $offset = $reader.ReadUInt32()
    if ($offset -gt ($stream.Length - 24)) { throw 'Invalid PE header offset.' }
    $stream.Position = $offset
    if ($reader.ReadUInt32() -ne 0x4550) { throw 'Invalid PE signature.' }
} finally { $reader.Dispose() }
# Compare the downloaded source ZIP with a freshly generated archive of exact HEAD.
# Git ZIP archives of a commit are deterministic on the same Git version.
$reference = Join-Path ([IO.Path]::GetTempPath()) ('nr-source-' + [Guid]::NewGuid().ToString('N') + '.zip')
try {
    & git -C $root archive --format=zip "--output=$reference" HEAD
    if ($LASTEXITCODE -ne 0) { throw 'Source archive regeneration failed.' }
    if ((Get-FileHash -LiteralPath $reference -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath (Join-Path $dir $names[1]) -Algorithm SHA256).Hash) { throw 'Source ZIP differs from exact checkout.' }
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $zip = [IO.Compression.ZipFile]::OpenRead((Join-Path $dir $names[1]))
    try {
        $members = @($zip.Entries | ForEach-Object FullName)
        foreach ($required in @('LICENSE','NOTICE.md','desktop/Cargo.lock','desktop/src/main.rs','desktop/tauri.conf.json','installer/windows/build.ps1','scripts/maturity-browser-e2e.js')) {
            if ($members -cnotcontains $required) { throw ('Missing source archive entry: ' + $required) }
        }
        if (@($members | Where-Object { $_ -match '(^|/)(\.git|node_modules|target|dist)(/|$)|(^|/)\.env$' }).Count) { throw 'Unexpected generated/private source entry.' }
        Write-Output ('PASS: source archive matches exact checkout; entries=' + $members.Count)
    } finally { $zip.Dispose() }
} finally {
    if (Test-Path -LiteralPath $reference) { Remove-Item -LiteralPath $reference -Force }
}
$head = & git -C $root rev-parse HEAD
if ($LASTEXITCODE -ne 0) { throw 'HEAD read failed.' }
$tree = & git -C $root rev-parse 'HEAD^{tree}'
if ($LASTEXITCODE -ne 0) { throw 'Tree read failed.' }
if ($Independent -and ($head -cne $ExpectedHead -or $tree -cne $ExpectedTree)) { throw 'Independent source identity mismatch.' }
$sbom = Get-Content -LiteralPath (Join-Path $dir 'NusaRiksa-sbom.cdx.json') -Raw | ConvertFrom-Json
if ($sbom.bomFormat -cne 'CycloneDX' -or $sbom.specVersion -cne '1.5' -or $sbom.version -ne 1 -or $sbom.metadata.component.name -cne 'NusaRiksa') { throw 'Invalid SBOM identity.' }
$bindings = @{'nusariksa:git-head'=$head;'nusariksa:git-tree'=$tree;'nusariksa:release-status'='evaluation-only'}
foreach ($key in $bindings.Keys) {
    $values = @($sbom.metadata.properties | Where-Object name -ceq $key)
    if ($values.Count -ne 1 -or $values[0].value -cne $bindings[$key]) { throw 'SBOM binding mismatch.' }
}
$refs = @($sbom.components | ForEach-Object { $_.'bom-ref' })
if ($refs.Count -ne @($refs | Sort-Object -Unique).Count -or $refs -cnotcontains 'npm:node_modules/pg' -or
    -not @($refs | Where-Object { $_ -cmatch '^cargo:tauri@' }).Count) { throw 'Incomplete SBOM inventory.' }
$lock = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'dependencies.json') -Raw | ConvertFrom-Json
foreach ($name in @('node','postgresql','winsw','webview2')) {
    $runtime = @($sbom.components | Where-Object { $_.'bom-ref' -ceq ('runtime:' + $name) })
    $expectedRuntime = $lock.$name
    if ($runtime.Count -ne 1 -or $runtime[0].version -cne $expectedRuntime.version -or
        @($runtime[0].hashes | Where-Object { $_.alg -ceq 'SHA-256' -and $_.content -ceq $expectedRuntime.sha256 }).Count -ne 1) { throw 'SBOM runtime lock mismatch.' }
}
Write-Output ('PASS: source-bound distribution SBOM; components=' + $refs.Count)
Write-Output ('PASS: downloaded evaluation artifact; HEAD=' + $head + '; TREE=' + $tree)
if ($Independent) { Write-Output 'PASS: independent runner artifact verification without local build.' }
