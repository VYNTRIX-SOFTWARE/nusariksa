. (Join-Path $PSScriptRoot 'common.ps1')
$directory = Join-Path ([IO.Path]::GetTempPath()) ('nr-file-replace-' + [Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $directory | Out-Null
try {
    $target = Join-Path $directory 'server.json'
    $candidate = Join-Path $directory 'candidate.tmp'
    Write-PrivateText $target '{"mode":"local"}'
    $original = (Get-FileHash -LiteralPath $target).Hash
    $acl = Get-ConfigurationFileAccessPolicy $target
    Write-PrivateText $candidate '{"mode":"lan"}'
    $expected = (Get-FileHash -LiteralPath $candidate).Hash
    Replace-ConfigurationFile $candidate $target
    if (Test-Path -LiteralPath $candidate) { throw 'Replacement source still exists.' }
    if ((Get-FileHash -LiteralPath $target).Hash -ne $expected) { throw 'Replacement bytes mismatch.' }
    if ((Get-ConfigurationFileAccessPolicy $target) -cne $acl) { throw 'Replacement access policy mismatch.' }
    Write-PrivateText $candidate '{"mode":"local"}'
    Replace-ConfigurationFile $candidate $target
    if ((Get-FileHash -LiteralPath $target).Hash -ne $original) { throw 'Restoration bytes mismatch.' }
    if ((Get-ConfigurationFileAccessPolicy $target) -cne $acl) { throw 'Restoration access policy mismatch.' }
    Write-Output 'PASS: Windows PowerShell atomic configuration replacement and restoration preserve bytes and ACL.'
} finally { Remove-Item -LiteralPath $directory -Recurse -Force }
