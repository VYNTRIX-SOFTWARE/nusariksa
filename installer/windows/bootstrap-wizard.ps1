# First administrator: local Windows administrator, one-use activation code,
# final password via private stdin. No default credential or public setup endpoint.
. (Join-Path $PSScriptRoot 'common.ps1')
if ($PSScriptRoot -ine (Join-Path $AppRoot 'tools')) { throw 'Lokasi penyiapan awal tidak valid.' }
Assert-NotLink $AppRoot
Assert-NotLink $PSScriptRoot
Assert-NotLink $PSCommandPath
$identity = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $identity.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    $ps = Join-Path ([Environment]::SystemDirectory) 'WindowsPowerShell\v1.0\powershell.exe'
    Start-Process -FilePath $ps -Verb RunAs -ArgumentList @('-NoProfile','-STA','-WindowStyle','Hidden','-ExecutionPolicy','Bypass','-File',('"' + $PSCommandPath + '"'))
    return
}
Assert-Admin
if (-not [Environment]::UserInteractive) { throw 'Gunakan komputer server secara langsung.' }
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[Windows.Forms.Application]::EnableVisualStyles()
function Show-SetupMessage([string]$Text) { [void][Windows.Forms.MessageBox]::Show($Text,'NusaRiksa - Penyiapan awal') }
. (Join-Path $PSScriptRoot 'initial-setup-process.ps1')
$session = @{ Process = $null; State = $null; Clock = $null }
$form = $null
$timer = $null
function Close-SetupSession {
    if ($session.Process) {
        if (-not $session.Process.HasExited) { $session.Process.StandardInput.Close(); if (-not $session.Process.WaitForExit(5000)) { throw 'Sesi sebelumnya belum berhenti.' } }
        $session.Process.Dispose()
        $session.Process = $null
    }
    $session.State = $null
}
function Renew-SetupSession {
    Close-SetupSession
    $session.Clock = [Diagnostics.Stopwatch]::StartNew()
    $session.Process = Start-InitialSetupProcess
    $task = $session.Process.StandardOutput.ReadLineAsync()
    if (-not $task.Wait(15000)) { throw 'Pemeriksaan database melebihi batas waktu.' }
    $session.State = $task.Result | ConvertFrom-Json
    if ($session.State.status -cne 'configured' -and
        ($session.State.status -cne 'ready' -or $session.State.code -cnotmatch '^[a-f0-9]{64}
try {
    Renew-SetupSession
    if ($session.State.status -ceq 'configured') { Show-SetupMessage 'Administrator pertama sudah dibuat. Masuk menggunakan akun yang tersedia.'; return }
    $form = New-Object Windows.Forms.Form
    $form.Text = 'NusaRiksa - Penyiapan awal'
    $form.StartPosition = 'CenterScreen'
    $form.ClientSize = New-Object Drawing.Size(600,574)
    $form.FormBorderStyle = 'FixedDialog'
    $form.MaximizeBox = $false
    $form.MinimizeBox = $false
    $form.Font = New-Object Drawing.Font('Segoe UI',10)
    $form.BackColor = [Drawing.Color]::White
    $icon = Join-Path $AppRoot 'nusariksa.ico'
    if (Test-Path -LiteralPath $icon -PathType Leaf) { $form.Icon = New-Object Drawing.Icon($icon) }
    $header = New-Object Windows.Forms.Panel
    $header.Location = New-Object Drawing.Point(0,0)
    $header.Size = New-Object Drawing.Size(600,80)
    $header.BackColor = [Drawing.ColorTranslator]::FromHtml('#0B1B32')
    $title = New-Object Windows.Forms.Label
    $title.Text = 'NusaRiksa  |  Administrator pertama'
    $title.ForeColor = [Drawing.Color]::White
    $title.Font = New-Object Drawing.Font('Segoe UI',16,[Drawing.FontStyle]::Bold)
    $title.Location = New-Object Drawing.Point(22,20)
    $title.Size = New-Object Drawing.Size(550,36)
    $header.Controls.Add($title); $form.Controls.Add($header)
    function New-SetupLabel([string]$Text,[int]$Y) {
        $label = New-Object Windows.Forms.Label
        $label.Text = $Text
        $label.Location = New-Object Drawing.Point(22,$Y)
        $label.Size = New-Object Drawing.Size(556,23)
        $form.Controls.Add($label)
    }
    function New-SetupText([int]$Y,[int]$Length,[switch]$Masked) {
        $field = New-Object Windows.Forms.TextBox
        $field.Location = New-Object Drawing.Point(22,$Y)
        $field.Size = New-Object Drawing.Size(556,27)
        $field.MaxLength = $Length
        $field.UseSystemPasswordChar = [bool]$Masked
        $form.Controls.Add($field)
        return $field
    }
    New-SetupLabel 'Nama lembaga' 94
    $institution = New-SetupText 117 200
    New-SetupLabel 'Jenis lembaga' 149
    $kind = New-Object Windows.Forms.ComboBox
    $kind.Location = New-Object Drawing.Point(22,172)
    $kind.Size = New-Object Drawing.Size(556,27)
    $kind.DropDownStyle = 'DropDownList'
    [void]$kind.Items.AddRange(@('BPR','BPRS'))
    $kind.SelectedIndex = 0
    $form.Controls.Add($kind)
    New-SetupLabel 'Email administrator' 204
    $email = New-SetupText 227 254
    New-SetupLabel 'Kode aktivasi sekali pakai (berlaku 10 menit)' 259
    $displayCode = New-SetupText 282 64
    $displayCode.ReadOnly = $true
    $displayCode.Text = $session.State.code
    New-SetupLabel 'Salin kode di atas ke kolom ini' 314
    $confirmCode = New-SetupText 337 64
    New-SetupLabel 'Kata sandi baru (minimal 12 karakter)' 369
    $password = New-SetupText 392 1024 -Masked
    New-SetupLabel 'Ulangi kata sandi baru' 424
    $confirmation = New-SetupText 447 1024 -Masked
    $note = New-Object Windows.Forms.Label
    $note.Text = 'Kode aktivasi bukan kata sandi. Akun dibuat setelah semua isian valid.'
    $note.Location = New-Object Drawing.Point(22,482)
    $note.Size = New-Object Drawing.Size(556,25)
    $form.Controls.Add($note)
    $next = New-Object Windows.Forms.Button
    $next.Text = 'Buat akun'
    $next.Location = New-Object Drawing.Point(340,522)
    $next.Size = New-Object Drawing.Size(135,34)
    $next.FlatStyle = 'Flat'
    $next.BackColor = [Drawing.ColorTranslator]::FromHtml('#0A3E7F')
    $next.ForeColor = [Drawing.Color]::White
    $next.Add_Click({
        if (Test-SetupExpired) { Show-SetupMessage 'Kode kedaluwarsa. Klik Buat kode baru.'; return }
        if ($institution.Text.Trim().Length -lt 2 -or $institution.Text -match '[\x00-\x1f]' -or
            $email.Text.Trim() -notmatch '^[^\s@]+@[^\s@]+\.[^\s@]+$') {
            Show-SetupMessage 'Periksa nama lembaga dan email.'; return
        }
        if ($confirmCode.Text -cne $session.State.code) { Show-SetupMessage 'Kode aktivasi tidak sesuai.'; return }
        $length = [Text.Encoding]::UTF8.GetByteCount($password.Text)
        if ($length -lt 12 -or $length -gt 1024 -or $password.Text -ceq $session.State.code -or $password.Text -cne $confirmation.Text) {
            Show-SetupMessage 'Gunakan kata sandi baru minimal 12 karakter, berbeda dari kode aktivasi, dan ulangi dengan benar.'; return
        }
        $form.DialogResult = [Windows.Forms.DialogResult]::OK
        $form.Close()
    })
    $form.Controls.Add($next); $form.AcceptButton = $next
    $cancel = New-Object Windows.Forms.Button
    $cancel.Text = 'Batal'
    $cancel.Location = New-Object Drawing.Point(485,522)
    $cancel.Size = New-Object Drawing.Size(93,34)
    $cancel.DialogResult = [Windows.Forms.DialogResult]::Cancel
    $form.Controls.Add($cancel); $form.CancelButton = $cancel
    $renew = New-Object Windows.Forms.Button
    $renew.Text = 'Buat kode baru'
    $renew.Location = New-Object Drawing.Point(22,522)
    $renew.Size = New-Object Drawing.Size(150,34)
    $renew.Add_Click({
        $timer.Stop()
        $next.Enabled = $false
        $displayCode.Clear(); $confirmCode.Clear()
        try {
            Renew-SetupSession
            if ($session.State.status -ceq 'configured') {
                Show-SetupMessage 'Administrator pertama sudah dibuat. Masuk menggunakan akun yang tersedia.'
                $form.DialogResult = [Windows.Forms.DialogResult]::Cancel
                $form.Close()
                return
            }
            $displayCode.Text = $session.State.code
            $next.Enabled = $true
            $timer.Start()
        } catch {
            $note.Text = 'Kode tidak tersedia. Klik Buat kode baru untuk mencoba lagi.'
        }
    })
    $form.Controls.Add($renew)
    $timer = New-Object Windows.Forms.Timer
    $timer.Interval = 1000
    $timer.Add_Tick({
        if (Test-SetupExpired) {
            $note.Text = 'Kode kedaluwarsa. Klik Buat kode baru.'
            $next.Enabled = $false
            $displayCode.Clear(); $confirmCode.Clear()
            $timer.Stop()
        } else {
            $remaining = [int][Math]::Max(0, [Math]::Ceiling(600 - $session.Clock.Elapsed.TotalSeconds))
            $note.Text = ('Kode berlaku {0:D2}:{1:D2}. Kode aktivasi bukan kata sandi.' -f [int][Math]::Floor($remaining/60),($remaining % 60))
        }
    })
    $timer.Start()
    if ($form.ShowDialog() -ne [Windows.Forms.DialogResult]::OK) { return }
    $timer.Stop()
    if (Test-SetupExpired) { throw 'Kode aktivasi sudah kedaluwarsa. Buka kembali Penyiapan Awal.' }
    $process = $session.Process
    $json = ConvertTo-Json -Compress -InputObject ([ordered]@{
        institutionName=$institution.Text.Trim();institutionKind=[string]$kind.SelectedItem
        email=$email.Text.Trim();password=$password.Text;confirmation=$confirmation.Text;code=$confirmCode.Text
    })
    $bytes = [Text.Encoding]::UTF8.GetBytes($json)
    try {
        $process.StandardInput.WriteLine([Convert]::ToBase64String($bytes))
        $process.StandardInput.Close()
    } finally {
        [Array]::Clear($bytes,0,$bytes.Length)
        $json = $null; $password.Clear(); $confirmation.Clear(); $confirmCode.Clear(); $displayCode.Clear()
    }
    $resultTask = $process.StandardOutput.ReadLineAsync()
    if (-not $resultTask.Wait(30000)) { throw 'Hasil penyiapan belum tersedia. Buka kembali Penyiapan Awal untuk memeriksa status.' }
    $result = $resultTask.Result | ConvertFrom-Json
    if (-not $process.WaitForExit(10000) -or $process.ExitCode -ne 0 -or $result.status -cne 'created') {
        throw 'Akun belum dapat dikonfirmasi. Buka kembali Penyiapan Awal untuk memeriksa status.'
    }
    Show-SetupMessage 'Akun administrator telah dibuat. Buka NusaRiksa dan masuk menggunakan email serta kata sandi baru.'
} catch {
    Show-SetupMessage 'Penyiapan awal tidak selesai. Pastikan layanan berjalan, lalu buka kembali Penyiapan Awal NusaRiksa untuk memeriksa status. Data yang sudah tersimpan tidak dihapus.'
    exit 1
} finally {
    if ($timer) { $timer.Stop(); $timer.Dispose() }
    if ($form) { $form.Dispose() }
    if ($session.Process) {
        if (-not $session.Process.HasExited) { $session.Process.Kill(); $session.Process.WaitForExit() }
        $session.Process.Dispose()
    }
}
)) { throw 'Penyiapan awal tidak tersedia.' }
}
function Test-SetupExpired {
    return (-not $session.Process -or -not $session.State -or $session.State.status -cne 'ready' -or
        $session.Process.HasExited -or $session.Clock.Elapsed.TotalSeconds -ge 600)
}
try {
    $process = Start-InitialSetupProcess
    $lineTask = $process.StandardOutput.ReadLineAsync()
    if (-not $lineTask.Wait(15000)) { throw 'Pemeriksaan database melebihi batas waktu.' }
    $state = $lineTask.Result | ConvertFrom-Json
    if ($state.status -ceq 'configured') { Show-SetupMessage 'Administrator pertama sudah dibuat. Masuk menggunakan akun yang tersedia.'; return }
    if ($state.status -cne 'ready' -or $session.State.code -cnotmatch '^[a-f0-9]{64}$') { throw 'Penyiapan awal tidak tersedia.' }
    $form = New-Object Windows.Forms.Form
    $form.Text = 'NusaRiksa - Penyiapan awal'
    $form.StartPosition = 'CenterScreen'
    $form.ClientSize = New-Object Drawing.Size(600,574)
    $form.FormBorderStyle = 'FixedDialog'
    $form.MaximizeBox = $false
    $form.MinimizeBox = $false
    $form.Font = New-Object Drawing.Font('Segoe UI',10)
    $form.BackColor = [Drawing.Color]::White
    $icon = Join-Path $AppRoot 'nusariksa.ico'
    if (Test-Path -LiteralPath $icon -PathType Leaf) { $form.Icon = New-Object Drawing.Icon($icon) }
    $header = New-Object Windows.Forms.Panel
    $header.Location = New-Object Drawing.Point(0,0)
    $header.Size = New-Object Drawing.Size(600,80)
    $header.BackColor = [Drawing.ColorTranslator]::FromHtml('#0B1B32')
    $title = New-Object Windows.Forms.Label
    $title.Text = 'NusaRiksa  |  Administrator pertama'
    $title.ForeColor = [Drawing.Color]::White
    $title.Font = New-Object Drawing.Font('Segoe UI',16,[Drawing.FontStyle]::Bold)
    $title.Location = New-Object Drawing.Point(22,20)
    $title.Size = New-Object Drawing.Size(550,36)
    $header.Controls.Add($title); $form.Controls.Add($header)
    function New-SetupLabel([string]$Text,[int]$Y) {
        $label = New-Object Windows.Forms.Label
        $label.Text = $Text
        $label.Location = New-Object Drawing.Point(22,$Y)
        $label.Size = New-Object Drawing.Size(556,23)
        $form.Controls.Add($label)
    }
    function New-SetupText([int]$Y,[int]$Length,[switch]$Masked) {
        $field = New-Object Windows.Forms.TextBox
        $field.Location = New-Object Drawing.Point(22,$Y)
        $field.Size = New-Object Drawing.Size(556,27)
        $field.MaxLength = $Length
        $field.UseSystemPasswordChar = [bool]$Masked
        $form.Controls.Add($field)
        return $field
    }
    New-SetupLabel 'Nama lembaga' 94
    $institution = New-SetupText 117 200
    New-SetupLabel 'Jenis lembaga' 149
    $kind = New-Object Windows.Forms.ComboBox
    $kind.Location = New-Object Drawing.Point(22,172)
    $kind.Size = New-Object Drawing.Size(556,27)
    $kind.DropDownStyle = 'DropDownList'
    [void]$kind.Items.AddRange(@('BPR','BPRS'))
    $kind.SelectedIndex = 0
    $form.Controls.Add($kind)
    New-SetupLabel 'Email administrator' 204
    $email = New-SetupText 227 254
    New-SetupLabel 'Kode aktivasi sekali pakai (berlaku 10 menit)' 259
    $displayCode = New-SetupText 282 64
    $displayCode.ReadOnly = $true
    $displayCode.Text = $session.State.code
    New-SetupLabel 'Salin kode di atas ke kolom ini' 314
    $confirmCode = New-SetupText 337 64
    New-SetupLabel 'Kata sandi baru (minimal 12 karakter)' 369
    $password = New-SetupText 392 1024 -Masked
    New-SetupLabel 'Ulangi kata sandi baru' 424
    $confirmation = New-SetupText 447 1024 -Masked
    $note = New-Object Windows.Forms.Label
    $note.Text = 'Kode aktivasi bukan kata sandi. Akun dibuat setelah semua isian valid.'
    $note.Location = New-Object Drawing.Point(22,482)
    $note.Size = New-Object Drawing.Size(556,25)
    $form.Controls.Add($note)
    $next = New-Object Windows.Forms.Button
    $next.Text = 'Buat akun'
    $next.Location = New-Object Drawing.Point(340,522)
    $next.Size = New-Object Drawing.Size(135,34)
    $next.FlatStyle = 'Flat'
    $next.BackColor = [Drawing.ColorTranslator]::FromHtml('#0A3E7F')
    $next.ForeColor = [Drawing.Color]::White
    $next.Add_Click({
        if ($institution.Text.Trim().Length -lt 2 -or $institution.Text -match '[\x00-\x1f]' -or
            $email.Text.Trim() -notmatch '^[^\s@]+@[^\s@]+\.[^\s@]+$') {
            Show-SetupMessage 'Periksa nama lembaga dan email.'; return
        }
        if ($confirmCode.Text -cne $session.State.code) { Show-SetupMessage 'Kode aktivasi tidak sesuai.'; return }
        $length = [Text.Encoding]::UTF8.GetByteCount($password.Text)
        if ($length -lt 12 -or $length -gt 1024 -or $password.Text -ceq $session.State.code -or $password.Text -cne $confirmation.Text) {
            Show-SetupMessage 'Gunakan kata sandi baru minimal 12 karakter, berbeda dari kode aktivasi, dan ulangi dengan benar.'; return
        }
        $form.DialogResult = [Windows.Forms.DialogResult]::OK
        $form.Close()
    })
    $form.Controls.Add($next); $form.AcceptButton = $next
    $cancel = New-Object Windows.Forms.Button
    $cancel.Text = 'Batal'
    $cancel.Location = New-Object Drawing.Point(485,522)
    $cancel.Size = New-Object Drawing.Size(93,34)
    $cancel.DialogResult = [Windows.Forms.DialogResult]::Cancel
    $form.Controls.Add($cancel); $form.CancelButton = $cancel
    if ($form.ShowDialog() -ne [Windows.Forms.DialogResult]::OK) { return }
    if ($process.HasExited) { throw 'Kode aktivasi sudah kedaluwarsa. Buka kembali Penyiapan Awal.' }
    $json = ConvertTo-Json -Compress -InputObject ([ordered]@{
        institutionName=$institution.Text.Trim();institutionKind=[string]$kind.SelectedItem
        email=$email.Text.Trim();password=$password.Text;confirmation=$confirmation.Text;code=$confirmCode.Text
    })
    $bytes = [Text.Encoding]::UTF8.GetBytes($json)
    try {
        $process.StandardInput.WriteLine([Convert]::ToBase64String($bytes))
        $process.StandardInput.Close()
    } finally {
        [Array]::Clear($bytes,0,$bytes.Length)
        $json = $null; $password.Clear(); $confirmation.Clear(); $confirmCode.Clear(); $displayCode.Clear()
    }
    $resultTask = $process.StandardOutput.ReadLineAsync()
    if (-not $resultTask.Wait(30000)) { throw 'Hasil penyiapan belum tersedia. Buka kembali Penyiapan Awal untuk memeriksa status.' }
    $result = $resultTask.Result | ConvertFrom-Json
    if (-not $process.WaitForExit(10000) -or $process.ExitCode -ne 0 -or $result.status -cne 'created') {
        throw 'Akun belum dapat dikonfirmasi. Buka kembali Penyiapan Awal untuk memeriksa status.'
    }
    Show-SetupMessage 'Akun administrator telah dibuat. Buka NusaRiksa dan masuk menggunakan email serta kata sandi baru.'
} catch {
    Show-SetupMessage 'Penyiapan awal tidak selesai. Pastikan layanan berjalan, lalu buka kembali Penyiapan Awal NusaRiksa untuk memeriksa status. Data yang sudah tersimpan tidak dihapus.'
    exit 1
} finally {
    if ($form) { $form.Dispose() }
    if ($process) {
        if (-not $process.HasExited) { $process.Kill(); $process.WaitForExit() }
        $process.Dispose()
    }
}
