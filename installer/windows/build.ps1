[CmdletBinding()]
param([switch]$EvaluationBuild)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if (-not $EvaluationBuild) { throw 'Only evaluation builds are enabled; public distribution requires provenance and license review.' }
$root = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$lock = Get-Content (Join-Path $PSScriptRoot 'dependencies.json') -Raw | ConvertFrom-Json
$work = Join-Path ([IO.Path]::GetTempPath()) ('nr-' + [Guid]::NewGuid().ToString('N').Substring(0,12))
$stage = Join-Path $work 'stage'
$out = Join-Path $root 'dist'
function Run([string]$exe, [string[]]$argv) {
    & $exe @argv
    if ($LASTEXITCODE -ne 0) { throw "Build command failed: $([IO.Path]::GetFileName($exe))" }
}
function Fetch($item, [string]$target) {
    if ($item.sha256 -notmatch '^[0-9a-f]{64}$' -or $item.url -notmatch '^https://') { throw 'Invalid dependency lock.' }
    # Cache only immutable upstream downloads. Every cache hit is checked
    # against the committed SHA-256 before it is copied or used.
    if ($env:NR_RUNTIME_CACHE) {
        $cache = $env:NR_RUNTIME_CACHE
        New-Item -ItemType Directory -Path $cache -Force | Out-Null
        $cached = Join-Path $cache ($item.sha256 + '.bin')
        if (Test-Path -LiteralPath $cached) {
            if ((Get-FileHash -Algorithm SHA256 -LiteralPath $cached).Hash -ne $item.sha256) { throw 'Cached dependency checksum mismatch.' }
            Copy-Item -LiteralPath $cached -Destination $target
            Write-Output 'Verified cached dependency.'
        } else {
            Invoke-WebRequest -UseBasicParsing -Uri $item.url -OutFile $target
            if ((Get-FileHash -Algorithm SHA256 -LiteralPath $target).Hash -ne $item.sha256) { throw 'Dependency checksum mismatch.' }
            Copy-Item -LiteralPath $target -Destination $cached
        }
    } else {
        Invoke-WebRequest -UseBasicParsing -Uri $item.url -OutFile $target
    }
    if ((Get-FileHash -Algorithm SHA256 -LiteralPath $target).Hash -ne $item.sha256) { throw 'Dependency checksum mismatch.' }
}
# Extract only the PostgreSQL payload; pgAdmin is a separate desktop product.
# Do not expand its deep directory tree even temporarily on Windows.
function Expand-PostgresRuntime([string]$zip, [string]$destination) {
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    New-Item -ItemType Directory -Path $destination -ErrorAction Stop | Out-Null
    $prefix = [IO.Path]::GetFullPath($destination).TrimEnd('\') + '\'
    $archive = [IO.Compression.ZipFile]::OpenRead($zip)
    $skipped = 0
    try {
        foreach ($entry in $archive.Entries) {
            $name = $entry.FullName.Replace('\','/')
            if ($name -eq 'pgsql/' -or $name -eq 'pgsql') { continue }
            if (-not $name.StartsWith('pgsql/',[StringComparison]::OrdinalIgnoreCase)) { throw 'Unexpected PostgreSQL archive layout.' }
            $relative = $name.Substring(6)
            if ($relative -match '^(?i:pgAdmin 4)(/|$)') { $skipped++; continue }
            if ($relative -match '(^/|:|(^|/)\.\.?(/|$))') { throw 'Unsafe PostgreSQL archive entry.' }
            $target = [IO.Path]::GetFullPath((Join-Path $destination ($relative.Replace('/','\'))))
            if (-not $target.StartsWith($prefix,[StringComparison]::OrdinalIgnoreCase)) { throw 'Archive entry outside destination.' }
            if ($target.Length -ge 240) { throw "PostgreSQL runtime path exceeds staging budget: $relative" }
            if ($name.EndsWith('/')) {
                New-Item -ItemType Directory -Path $target -Force | Out-Null
            } else {
                New-Item -ItemType Directory -Path ([IO.Path]::GetDirectoryName($target)) -Force | Out-Null
                [IO.Compression.ZipFileExtensions]::ExtractToFile($entry,$target,$false)
            }
        }
    } finally { $archive.Dispose() }
    foreach ($required in @('bin\postgres.exe','bin\initdb.exe','bin\pg_ctl.exe','bin\pg_isready.exe','bin\psql.exe','bin\pg_dump.exe','bin\pg_restore.exe','lib','share\postgresql.conf.sample','share\pg_hba.conf.sample')) {
        if (-not (Test-Path -LiteralPath (Join-Path $destination $required))) { throw "Missing PostgreSQL runtime component: $required" }
    }
    if (Test-Path -LiteralPath (Join-Path $destination 'pgAdmin 4')) { throw 'pgAdmin must not be bundled.' }
    Write-Output "PostgreSQL runtime extracted; excluded pgAdmin entries: $skipped"
}
New-Item -ItemType Directory -Path $stage,$out -Force | Out-Null
try {
    $nodeZip = Join-Path $work 'node.zip'
    $pgZip = Join-Path $work 'postgresql.zip'
    Fetch $lock.node $nodeZip
    Fetch $lock.postgresql $pgZip
    Expand-Archive -LiteralPath $nodeZip -DestinationPath (Join-Path $work 'node')
    Move-Item (Join-Path $work ('node\node-v' + $lock.node.version + '-win-x64')) (Join-Path $stage 'runtime')
    Expand-PostgresRuntime $pgZip (Join-Path $stage 'postgresql')
    New-Item -ItemType Directory -Path (Join-Path $stage 'services'),(Join-Path $stage 'application'),(Join-Path $stage 'tools') | Out-Null
    Fetch $lock.winsw (Join-Path $stage 'services\NusaRiksa-Application.exe')
    $webviewInstaller = Join-Path $stage 'MicrosoftEdgeWebView2RuntimeInstallerX64.exe'
    Fetch $lock.webview2 $webviewInstaller
    $signature = Get-AuthenticodeSignature -LiteralPath $webviewInstaller
    if ($signature.Status -ne 'Valid' -or -not $signature.SignerCertificate -or
        $signature.SignerCertificate.Subject -notmatch '(^|,\s*)CN=Microsoft Corporation(,|$)') {
        throw 'WebView2 installer publisher signature is not valid.'
    }
    Write-Output ('Verified WebView2 offline installer: ' + $lock.webview2.version + ' SHA256=' + $lock.webview2.sha256)
    foreach ($mode in @('standalone','server','client')) {
        [IO.File]::WriteAllText((Join-Path $stage ('mode-' + $mode + '.txt')),$mode,(New-Object Text.UTF8Encoding($false)))
    }
    Copy-Item (Join-Path $PSScriptRoot 'WinSW-LICENSE.txt') (Join-Path $stage 'services\LICENSE.txt')
    foreach ($name in @('dependencies.json','install.ps1','reattach.ps1','repair.ps1','repair-preflight.ps1','archive-orphan.ps1','uninstall.ps1','common.ps1','bootstrap.ps1','bootstrap-wizard.ps1','initial-setup-process.ps1','configure-server.ps1','server-firewall.ps1','manager.ps1','manager-launch.ps1','manager-package-process.ps1','manager-audit.ps1')) {
        Copy-Item (Join-Path $PSScriptRoot $name) (Join-Path $stage 'tools')
    }
    $app = Join-Path $stage 'application'
    $archive = Join-Path $work 'source.zip'
    Run 'git' @('-C',$root,'archive','--format=zip','--output',$archive,'HEAD','apps','database','regulations','scripts','tools','docs','package.json','package-lock.json','README.md','LICENSE','LISENSI-PENGGUNA.txt','NOTICE.md','TRADEMARKS.md','SECURITY.md','CONTRIBUTING.md')
    Expand-Archive -LiteralPath $archive -DestinationPath $app
    $env:PATH = (Join-Path $stage 'runtime') + ';' + $env:PATH
    Push-Location $app
    try {
        Run (Join-Path $stage 'runtime\node.exe') @('scripts/check-node-runtime.js')
        # Re-run the early workflow gate against the exact bundled Node archive.
        & (Join-Path $PSScriptRoot 'manager-package-smoke.ps1') -NodeExecutable (Join-Path $stage 'runtime\node.exe') -ApplicationRoot $app
        Run (Join-Path $stage 'runtime\npm.cmd') @('ci','--ignore-scripts','--omit=dev')
    } finally { Pop-Location }
    $desktop = Join-Path $root 'desktop'
    Push-Location $desktop
    try {
        Run 'cargo' @('test','--locked','--target','x86_64-pc-windows-msvc')
        Run 'cargo' @('build','--release','--locked','--target','x86_64-pc-windows-msvc')
        $metadata = & cargo metadata --locked --format-version 1 --filter-platform x86_64-pc-windows-msvc
        if ($LASTEXITCODE -ne 0) { throw 'Cargo metadata failed.' }
        $metadataFile = Join-Path $work 'cargo-metadata.json'
        [IO.File]::WriteAllText($metadataFile,($metadata -join [Environment]::NewLine),(New-Object Text.UTF8Encoding($false)))
    } finally { Pop-Location }
    Copy-Item (Join-Path $desktop 'target\x86_64-pc-windows-msvc\release\NusaRiksa.exe') (Join-Path $stage 'NusaRiksa.exe')
    Copy-Item (Join-Path $desktop 'target\x86_64-pc-windows-msvc\release\NusaRiksaManager.exe') (Join-Path $stage 'NusaRiksaManager.exe')
    $iscc = Get-Command ISCC.exe -ErrorAction SilentlyContinue
    $compiler = if ($iscc) { $iscc.Source } else { Join-Path ([Environment]::GetFolderPath('ProgramFilesX86')) 'Inno Setup 6\ISCC.exe' }
    if (-not (Test-Path -LiteralPath $compiler -PathType Leaf)) { throw 'Inno Setup 6 compiler required.' }
    # Check both source and installed path lengths before invoking the compiler.
    $installRoot = Join-Path ([Environment]::GetFolderPath('ProgramFiles')) 'NusaRiksa'
    $tooLong = @(Get-ChildItem -LiteralPath $stage -Recurse -Force | Where-Object {
        $_.FullName.Length -ge 240 -or ($installRoot.Length + $_.FullName.Length - $stage.Length) -ge 240
    } | Select-Object -First 5)
    if ($tooLong.Count) { throw ('Installer path budget exceeded: ' + (($tooLong | ForEach-Object { $_.FullName.Substring($stage.Length) }) -join ', ')) }
    Run $compiler @("/DStageDir=$stage","/DOutputPath=$out",("/DWebView2Sha256=" + $lock.webview2.sha256),(Join-Path $PSScriptRoot 'nusariksa.iss'))
    $exe = Join-Path $out 'NusaRiksa-Setup-x64-evaluation.exe'
    if (-not (Test-Path -LiteralPath $exe)) { throw 'Installer missing.' }
    Run 'git' @('-C',$root,'archive','--format=zip','--output',(Join-Path $out 'NusaRiksa-source.zip'),'HEAD')
    $head = & git -C $root rev-parse HEAD
    if ($LASTEXITCODE -ne 0) { throw 'HEAD read failed.' }
    $updateDir = Join-Path $out 'update'
    $updateWork = Join-Path $out 'update-work'
    New-Item -ItemType Directory -Path $updateDir,$updateWork -Force | Out-Null
    $payload = Join-Path $updateWork 'upgrade-payload.zip'
    & (Join-Path $PSScriptRoot 'build-update-payload.ps1') -Stage $stage -Output $payload -SourceCommit $head -Icon (Join-Path $desktop 'icons\icon.ico')
    $payloadHash = (Get-FileHash -LiteralPath $payload -Algorithm SHA256).Hash.ToLowerInvariant()
    Run $compiler @("/DPayload=$payload","/DPayloadSha256=$payloadHash","/DOutputPath=$updateDir",(Join-Path $PSScriptRoot 'nusariksa-update.iss'))
    $updater = Join-Path $updateDir 'NusaRiksa-Update-x64-evaluation.exe'
    if (-not (Test-Path -LiteralPath $updater -PathType Leaf)) { throw 'Update installer missing.' }
    $updateHash = (Get-FileHash -LiteralPath $updater -Algorithm SHA256).Hash.ToLowerInvariant()
    [IO.File]::WriteAllText((Join-Path $updateDir 'SHA256SUMS.txt'),($updateHash + '  NusaRiksa-Update-x64-evaluation.exe' + [Environment]::NewLine),(New-Object Text.UTF8Encoding($false)))
    $tree = & git -C $root rev-parse 'HEAD^{tree}'
    if ($LASTEXITCODE -ne 0) { throw 'Tree read failed.' }
    $sbom = Join-Path $out 'NusaRiksa-sbom.cdx.json'
    Run (Join-Path $stage 'runtime\node.exe') @((Join-Path $app 'scripts\windows-distribution-sbom.js'),$app,$metadataFile,(Join-Path $PSScriptRoot 'dependencies.json'),$head,$tree,$sbom)
    $sums = foreach ($name in @('NusaRiksa-Setup-x64-evaluation.exe','NusaRiksa-source.zip','NusaRiksa-sbom.cdx.json')) {
        (Get-FileHash -Algorithm SHA256 -LiteralPath (Join-Path $out $name)).Hash.ToLowerInvariant() + '  ' + $name
    }
    [IO.File]::WriteAllLines((Join-Path $out 'SHA256SUMS.txt'),[string[]]$sums,(New-Object Text.UTF8Encoding($false)))
} finally {
    Remove-Item -LiteralPath $work -Recurse -Force
}
