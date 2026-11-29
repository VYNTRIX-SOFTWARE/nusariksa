param([Parameter(Mandatory=$true)][string]$Name,[Parameter(Mandatory=$true)][ValidateSet('BPR','BPRS')][string]$Kind,[Parameter(Mandatory=$true)][string]$Email)
. (Join-Path $PSScriptRoot 'common.ps1')
Assert-Admin
$adminEnv = Join-Path $DataRoot 'admin\provision.env'
$owner = (Get-Content -LiteralPath $adminEnv | Where-Object { $_.StartsWith('NR_OWNER_URL=') })
if (@($owner).Count -ne 1) { throw 'Konfigurasi administrator tidak valid.' }
$old = $env:DATABASE_URL
try {
    $env:DATABASE_URL = $owner.Substring('NR_OWNER_URL='.Length)
    Invoke-Checked $Node @((Join-Path $Application 'scripts\bootstrap-admin.js'),'--name',$Name,'--kind',$Kind,'--email',$Email)
} finally { $env:DATABASE_URL = $old }
