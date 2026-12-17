[CmdletBinding()]
param([Parameter(Mandatory=$true)][string]$Directory,[Parameter(Mandatory=$true)][string]$ExpectedSha256)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$names = @('NusaRiksa-Update-x64-evaluation.exe','SHA256SUMS.txt')
$items = @(Get-ChildItem -LiteralPath $Directory -Force)
if ($items.Count -ne 2 -or (Compare-Object @($names | Sort-Object) @($items.Name | Sort-Object) -CaseSensitive) -or
    @($items | Where-Object { $_.PSIsContainer -or ($_.Attributes -band [IO.FileAttributes]::ReparsePoint) }).Count) { throw 'Unexpected update artifact.' }
if ($ExpectedSha256 -cnotmatch '^[a-f0-9]{64}$') { throw 'Missing tested update identity.' }
$path = Join-Path $Directory $names[0]
$lines = @(Get-Content -LiteralPath (Join-Path $Directory $names[1]))
$hash = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLowerInvariant()
if ($hash -cne $ExpectedSha256 -or $lines.Count -ne 1 -or $lines[0] -cne ($hash + '  ' + $names[0])) { throw 'Update artifact checksum mismatch.' }
$reader = New-Object IO.BinaryReader([IO.File]::OpenRead($path))
try {
    if ($reader.BaseStream.Length -lt 1024 -or $reader.ReadUInt16() -ne 0x5a4d) { throw 'Invalid update executable.' }
    $reader.BaseStream.Position = 60
    $offset = $reader.ReadUInt32()
    if ($offset -gt ($reader.BaseStream.Length - 24)) { throw 'Invalid PE offset.' }
    $reader.BaseStream.Position = $offset
    if ($reader.ReadUInt32() -ne 0x4550) { throw 'Invalid PE signature.' }
} finally { $reader.Dispose() }
Write-Output ('PASS: tested update executable SHA256=' + $hash + ' bytes=' + (Get-Item -LiteralPath $path).Length)
