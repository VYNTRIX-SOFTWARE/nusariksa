[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)][string]$Stage,
    [Parameter(Mandatory=$true)][string]$Output,
    [Parameter(Mandatory=$true)][string]$SourceCommit,
    [Parameter(Mandatory=$true)][string]$Icon
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if ($SourceCommit -cnotmatch '^[a-f0-9]{40}$') { throw 'Invalid source commit.' }
Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem

# Internal evaluation payload, not an installer. The full installer remains
# unchanged. Never include PostgreSQL, Node.js, WebView2 or user data.
$stageRoot = (Resolve-Path -LiteralPath $Stage).Path.TrimEnd('\')
$files = New-Object 'System.Collections.Generic.List[object]'
function Add-PayloadFile([string]$Path,[string]$Name) {
    $item = Get-Item -LiteralPath $Path -Force
    if ($item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'Invalid payload file.' }
    if ($Name -match '(^/|:|(^|/)\.\.?(/|$))' -or $Name.Contains('\')) { throw 'Invalid payload entry.' }
    $files.Add([pscustomobject]@{path=$item.FullName;name=$Name;size=$item.Length;sha256=(Get-FileHash -LiteralPath $item.FullName -Algorithm SHA256).Hash.ToLowerInvariant()})
}
foreach ($folder in @('application','tools')) {
    $base = Join-Path $stageRoot $folder
    $pending = New-Object 'System.Collections.Generic.Stack[string]'
    $pending.Push($base)
    while ($pending.Count) {
        $path = $pending.Pop()
        $item = Get-Item -LiteralPath $path -Force
        if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Linked payload entry.' }
        if ($item.PSIsContainer) {
            foreach ($child in Get-ChildItem -LiteralPath $path -Force) { $pending.Push($child.FullName) }
        } else {
            Add-PayloadFile $item.FullName ($item.FullName.Substring($stageRoot.Length+1).Replace('\','/'))
        }
    }
}
foreach ($name in @('NusaRiksa.exe','NusaRiksaManager.exe')) { Add-PayloadFile (Join-Path $stageRoot $name) $name }
Add-PayloadFile $Icon 'nusariksa.ico'
$ordered = @($files | Sort-Object name)
if (@($ordered.name | Sort-Object -Unique).Count -ne $ordered.Count) { throw 'Duplicate payload entry.' }
foreach ($required in @('application/package-lock.json','tools/dependencies.json','application/scripts/windows-reattach-verify.js')) {
    if ($required -cnotin $ordered.name) { throw 'Required compatibility input missing.' }
}
$manifest = [ordered]@{
    format=1; kind='internal-upgrade-payload'; installable=$false; sourceCommit=$SourceCommit
    files=@($ordered | ForEach-Object { [ordered]@{name=$_.name;size=$_.size;sha256=$_.sha256} })
}
if (Test-Path -LiteralPath $Output) { throw 'Payload output already exists.' }
$stream = [IO.File]::Open($Output,[IO.FileMode]::CreateNew,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None)
try {
    $archive = New-Object IO.Compression.ZipArchive($stream,[IO.Compression.ZipArchiveMode]::Create,$true)
    try {
        foreach ($file in $ordered) {
            [void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile($archive,$file.path,$file.name,[IO.Compression.CompressionLevel]::Optimal)
        }
        $entry = $archive.CreateEntry('upgrade-payload-manifest.json')
        $writer = New-Object IO.StreamWriter($entry.Open(),(New-Object Text.UTF8Encoding($false)))
        try { $writer.Write(($manifest | ConvertTo-Json -Depth 5 -Compress)) } finally { $writer.Dispose() }
    } finally { $archive.Dispose() }
} finally { $stream.Dispose() }

# Read back the actual compressed bytes, including hidden npm files.
$archive = [IO.Compression.ZipFile]::OpenRead($Output)
try {
    if ($archive.Entries.Count -ne ($ordered.Count+1)) { throw 'Payload entry count mismatch.' }
    foreach ($file in $ordered) {
        $entry = $archive.GetEntry($file.name)
        if (-not $entry -or $entry.Length -ne $file.size) { throw 'Payload entry missing or truncated.' }
        $inputStream = $entry.Open()
        $sha = [Security.Cryptography.SHA256]::Create()
        try { $hash = [BitConverter]::ToString($sha.ComputeHash($inputStream)).Replace('-','').ToLowerInvariant() }
        finally { $sha.Dispose(); $inputStream.Dispose() }
        if ($hash -cne $file.sha256) { throw 'Payload checksum mismatch.' }
    }
} finally { $archive.Dispose() }
$length = (Get-Item -LiteralPath $Output).Length
Write-Output ("PASS: internal lightweight payload verified; files={0}; bytes={1}" -f $ordered.Count,$length)
