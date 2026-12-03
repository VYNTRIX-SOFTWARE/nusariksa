# Local-only setup form. No web listener, automatic elevation or password handling.
. (Join-Path $PSScriptRoot 'common.ps1')
Assert-Admin
if (-not [Environment]::UserInteractive -or [Console]::IsInputRedirected -or [Console]::IsOutputRedirected) {
    throw 'PowerShell interaktif pada komputer server diperlukan.'
}
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[Windows.Forms.Application]::EnableVisualStyles()
$form = New-Object Windows.Forms.Form
$form.Text = 'NusaRiksa - Penyiapan awal'
$form.StartPosition = 'CenterScreen'
$form.ClientSize = New-Object Drawing.Size(520,310)
$form.FormBorderStyle = 'FixedDialog'
$form.MaximizeBox = $false
$form.MinimizeBox = $false
function New-SetupLabel([string]$Text,[int]$Y) {
    $label = New-Object Windows.Forms.Label
    $label.Text = $Text
    $label.Location = New-Object Drawing.Point(20,$Y)
    $label.Size = New-Object Drawing.Size(480,23)
    $form.Controls.Add($label)
}
function New-SetupText([int]$Y,[int]$Length) {
    $textBox = New-Object Windows.Forms.TextBox
    $textBox.Location = New-Object Drawing.Point(20,$Y)
    $textBox.Size = New-Object Drawing.Size(480,27)
    $textBox.MaxLength = $Length
    $form.Controls.Add($textBox)
    return $textBox
}
New-SetupLabel 'Nama lembaga' 12
$institution = New-SetupText 35 200
New-SetupLabel 'Jenis lembaga' 70
$kind = New-Object Windows.Forms.ComboBox
$kind.Location = New-Object Drawing.Point(20,93)
$kind.Size = New-Object Drawing.Size(480,27)
$kind.DropDownStyle = 'DropDownList'
[void]$kind.Items.AddRange(@('BPR','BPRS'))
$kind.SelectedIndex = 0
$form.Controls.Add($kind)
New-SetupLabel 'Email administrator pertama' 128
$email = New-SetupText 151 254
$note = New-Object Windows.Forms.Label
$note.Text = 'Password dan konfirmasi sekali pakai dimasukkan di terminal lokal setelah formulir ditutup. Tidak ada password default.'
$note.Location = New-Object Drawing.Point(20,190)
$note.Size = New-Object Drawing.Size(480,45)
$form.Controls.Add($note)
$next = New-Object Windows.Forms.Button
$next.Text = 'Lanjut'
$next.Location = New-Object Drawing.Point(320,253)
$next.Size = New-Object Drawing.Size(85,32)
$next.Add_Click({
    if ($institution.Text.Trim().Length -lt 2 -or $institution.Text -match '[\x00-\x1f]' -or
        $email.Text.Trim() -notmatch '^[^\s@]+@[^\s@]+\.[^\s@]+$') {
        [void][Windows.Forms.MessageBox]::Show('Periksa nama lembaga dan email.','Data belum valid')
        return
    }
    $form.DialogResult = [Windows.Forms.DialogResult]::OK
    $form.Close()
})
$form.Controls.Add($next)
$form.AcceptButton = $next
$cancel = New-Object Windows.Forms.Button
$cancel.Text = 'Batal'
$cancel.Location = New-Object Drawing.Point(415,253)
$cancel.Size = New-Object Drawing.Size(85,32)
$cancel.DialogResult = [Windows.Forms.DialogResult]::Cancel
$form.Controls.Add($cancel)
$form.CancelButton = $cancel
try {
    if ($form.ShowDialog() -ne [Windows.Forms.DialogResult]::OK) { return }
    $nameValue = $institution.Text.Trim()
    $kindValue = [string]$kind.SelectedItem
    $emailValue = $email.Text.Trim()
} finally { $form.Dispose() }
# Reuse the existing administrator bootstrap path. No secret enters this form.
& (Join-Path $PSScriptRoot 'bootstrap.ps1') -Name $nameValue -Kind $kindValue -Email $emailValue -ConfirmSetup
