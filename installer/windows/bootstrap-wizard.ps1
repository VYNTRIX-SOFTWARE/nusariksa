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
        if (-not $session.Process.HasExited) {
            $session.Process.StandardInput.Close()
            if (-not $session.Process.WaitForExit(5000)) { throw 'Sesi sebelumnya belum berhenti.' }
        }
        $session.Process.Dispose()
        $session.Process = $null
    }
    $session.State = $null
}
function Test-SetupExpired {
    return (-not $session.Process -or -not $session.State -or $session.State.status -cne 'ready' -or
        $session.Process.HasExited -or $session.Clock.Elapsed.TotalSeconds -ge 600)
}
# The code is not displayed or copied to the clipboard. A deliberate local
# activation confirmation binds the current one-time code to this form.
$ui = @{ Step=1; Busy=''; Task=$null; Clock=$null; Confirmed=$null; Complete=$false; Uncertain=$false; Failed=$false }
function Color([string]$Hex) { return [Drawing.ColorTranslator]::FromHtml($Hex) }
function Label($Parent,[string]$Text,[int]$X,[int]$Y,[int]$W,[int]$H,[int]$Size=10,[string]$Ink='#334155',[switch]$Bold) {
    $c = New-Object Windows.Forms.Label
    $c.Text=$Text; $c.UseMnemonic=$false; $c.Location=New-Object Drawing.Point($X,$Y); $c.Size=New-Object Drawing.Size($W,$H)
    $style = if ($Bold) { [Drawing.FontStyle]::Bold } else { [Drawing.FontStyle]::Regular }
    $c.Font=New-Object Drawing.Font('Segoe UI',$Size,$style)
    $c.ForeColor=Color $Ink
    $Parent.Controls.Add($c)
    return $c
}
function Panel($Parent,[int]$X,[int]$Y,[int]$W,[int]$H,[string]$Fill) {
    $c=New-Object Windows.Forms.Panel
    $c.Location=New-Object Drawing.Point($X,$Y); $c.Size=New-Object Drawing.Size($W,$H)
    $c.BackColor=Color $Fill
    $Parent.Controls.Add($c)
    return $c
}
function Field($Parent,[string]$Name,[int]$Y,[int]$Length,[switch]$Masked) {
    $c=New-Object Windows.Forms.TextBox
    $c.AccessibleName=$Name; $c.Location=New-Object Drawing.Point(0,$Y)
    $c.Size=New-Object Drawing.Size(454,32); $c.Font=New-Object Drawing.Font('Segoe UI',12)
    $c.BorderStyle='FixedSingle'; $c.MaxLength=$Length; $c.UseSystemPasswordChar=[bool]$Masked
    $Parent.Controls.Add($c)
    return $c
}
function Button($Parent,[string]$Text,[int]$X,[int]$Y,[int]$W,[switch]$Primary) {
    $c=New-Object Windows.Forms.Button
    $c.Text=$Text; $c.Location=New-Object Drawing.Point($X,$Y); $c.Size=New-Object Drawing.Size($W,40)
    $c.FlatStyle='Flat'; $c.FlatAppearance.BorderColor=Color '#CBD5E1'
    if ($Primary) { $c.BackColor=Color '#0A3E7F'; $c.ForeColor=[Drawing.Color]::White; $c.FlatAppearance.BorderSize=0 }
    else { $c.BackColor=[Drawing.Color]::White; $c.ForeColor=Color '#243B53' }
    $c.Font=New-Object Drawing.Font('Segoe UI',10,[Drawing.FontStyle]::Bold)
    $Parent.Controls.Add($c)
    return $c
}
try {
    $form=New-Object Windows.Forms.Form
    $form.Text='NusaRiksa - Penyiapan awal'
    $form.StartPosition='CenterScreen'
    $form.AutoScaleMode='Dpi'
    $form.ClientSize=New-Object Drawing.Size(750,572)
    $form.FormBorderStyle='FixedDialog'; $form.MaximizeBox=$false; $form.MinimizeBox=$false
    $form.Font=New-Object Drawing.Font('Segoe UI',10)
    $form.BackColor=[Drawing.Color]::White
    $form.AutoScroll=$true
    $screen=[Windows.Forms.Screen]::PrimaryScreen.WorkingArea
    if ($form.Width -gt $screen.Width -or $form.Height -gt $screen.Height) {
        $form.Size=New-Object Drawing.Size(([Math]::Min($form.Width,$screen.Width)),([Math]::Min($form.Height,$screen.Height)))
    }
    $icon=Join-Path $AppRoot 'nusariksa.ico'
    if (Test-Path -LiteralPath $icon -PathType Leaf) { $form.Icon=New-Object Drawing.Icon($icon) }

    $rail=Panel $form 0 0 226 572 '#0B1B32'
    [void](Label $rail 'NusaRiksa' 24 25 178 36 20 '#FFFFFF' -Bold)
    [void](Label $rail 'PENYIAPAN AWAL' 25 66 176 22 9 '#8CB9E2' -Bold)
    [void](Label $rail 'Siapkan ruang kerja Anda' 24 118 180 62 16 '#FFFFFF' -Bold)
    [void](Label $rail 'Dua langkah untuk membuat lembaga dan akun administrator pertama.' 25 190 176 80 10 '#CBD5E1')
    $rail1=Label $rail '01   Identitas lembaga' 25 293 183 27 11 '#FFFFFF' -Bold
    $rail2=Label $rail '02   Keamanan akun' 25 334 183 27 11 '#8496AD'
    [void](Panel $rail 25 401 174 1 '#34465F')
    [void](Label $rail 'Penyiapan lokal' 25 422 176 26 11 '#FFFFFF' -Bold)
    [void](Label $rail 'Hanya dilakukan oleh administrator Windows pada komputer ini.' 25 455 176 77 10 '#CBD5E1')

    $heading=Label $form 'Identitas lembaga' 258 25 460 39 23 '#0B1B32' -Bold
    $subheading=Label $form 'Masukkan informasi lembaga dan email untuk akun pertama.' 260 72 454 46 11 '#475569'
    $identityPage=Panel $form 260 126 454 326 '#FFFFFF'
    $securityPage=Panel $form 260 126 454 326 '#FFFFFF'
    $securityPage.Visible=$false

    [void](Label $identityPage 'Nama lembaga' 0 0 454 24 10 '#1E293B' -Bold)
    $institution=Field $identityPage 'Nama lembaga' 28 200
    [void](Label $identityPage 'Gunakan nama resmi BPR atau BPRS.' 0 65 454 24 9 '#64748B')
    [void](Label $identityPage 'Jenis lembaga' 0 97 454 24 10 '#1E293B' -Bold)
    $kind=New-Object Windows.Forms.ComboBox
    $kind.AccessibleName='Jenis lembaga'; $kind.Location=New-Object Drawing.Point(0,125)
    $kind.Size=New-Object Drawing.Size(454,32); $kind.Font=New-Object Drawing.Font('Segoe UI',12)
    $kind.DropDownStyle='DropDownList'; [void]$kind.Items.AddRange(@('BPR','BPRS')); $kind.SelectedIndex=0
    $identityPage.Controls.Add($kind)
    [void](Label $identityPage 'Email administrator' 0 183 454 24 10 '#1E293B' -Bold)
    $email=Field $identityPage 'Email administrator' 211 254
    [void](Label $identityPage 'Email ini digunakan untuk masuk ke NusaRiksa.' 0 248 454 38 9 '#64748B')

    [void](Label $securityPage 'Kata sandi baru' 0 0 454 24 10 '#1E293B' -Bold)
    $password=Field $securityPage 'Kata sandi baru' 28 1024 -Masked
    $passwordHint=Label $securityPage 'Minimal 12 karakter. Gunakan kata sandi yang unik.' 0 64 454 25 9 '#64748B'
    [void](Label $securityPage 'Ulangi kata sandi' 0 91 454 24 10 '#1E293B' -Bold)
    $confirmation=Field $securityPage 'Ulangi kata sandi' 119 1024 -Masked
    $show=New-Object Windows.Forms.CheckBox
    $show.Text='Tampilkan kata sandi'; $show.Location=New-Object Drawing.Point(0,154)
    $show.Size=New-Object Drawing.Size(454,25); $securityPage.Controls.Add($show)
    $show.Add_CheckedChanged({ $password.UseSystemPasswordChar=-not $show.Checked; $confirmation.UseSystemPasswordChar=-not $show.Checked })

    $activation=Panel $securityPage 0 191 454 127 '#F0F5FA'
    [void](Label $activation 'Aktivasi lokal' 13 9 220 24 11 '#0A3E7F' -Bold)
    $countdown=Label $activation 'Belum siap' 285 9 155 24 10 '#0A3E7F' -Bold
    $countdown.TextAlign='MiddleRight'
    $activationHint=Label $activation 'Konfirmasi izin pembuatan akun. Kode sekali pakai dikelola secara lokal.' 13 36 428 38 9 '#475569'
    $authorize=Button $activation 'Konfirmasi aktivasi' 13 79 202 -Primary
    $renew=Button $activation 'Buat kode baru' 234 79 207
    $authorize.Enabled=$false; $renew.Enabled=$false

    $feedback=Label $form '' 260 456 454 42 10 '#B42318'
    $progress=New-Object Windows.Forms.ProgressBar
    $progress.Location=New-Object Drawing.Point(260,496); $progress.Size=New-Object Drawing.Size(454,6)
    $progress.Style='Marquee'; $progress.MarqueeAnimationSpeed=25; $progress.Visible=$false
    $form.Controls.Add($progress)
    [void](Panel $form 226 510 524 1 '#E2E8F0')
    $back=Button $form 'Kembali' 260 521 98
    $cancel=Button $form 'Batal' 443 521 105
    $next=Button $form 'Lanjut' 560 521 154 -Primary
    $cancel.DialogResult=[Windows.Forms.DialogResult]::Cancel
    $form.CancelButton=$cancel; $form.AcceptButton=$next
    $back.Visible=$false

    function Feedback([string]$Text,[switch]$Info) {
        $feedback.ForeColor=Color $(if ($Info) { '#0A3E7F' } else { '#B42318' })
        $feedback.Text=$Text
    }
    function UpdateControls {
        $busy=$ui.Busy -ne ''
        $progress.Visible=$busy
        $back.Enabled=-not $busy
        $cancel.Enabled=-not $busy
        $next.Enabled=-not $busy
        $institution.Enabled=-not $busy; $kind.Enabled=-not $busy; $email.Enabled=-not $busy
        $password.Enabled=-not $busy; $confirmation.Enabled=-not $busy; $show.Enabled=-not $busy
        $renew.Enabled=-not $busy -and -not $ui.Complete -and -not $ui.Uncertain
        $authorize.Enabled=-not $busy -and -not (Test-SetupExpired) -and -not $ui.Complete -and -not $ui.Uncertain
        if ($ui.Step -eq 2 -and -not $ui.Complete -and -not $ui.Uncertain) {
            $next.Enabled=-not $busy -and -not (Test-SetupExpired) -and $ui.Confirmed -ceq $session.State.code
        }
        if ($ui.Complete -or $ui.Uncertain) { $back.Enabled=$false; $cancel.Visible=$false }
    }
    function OpenActivation {
        $ui.Confirmed=$null
        $authorize.Text='Konfirmasi aktivasi'
        $countdown.Text='Menyiapkan...'
        $activationHint.Text='Memeriksa database dan membuat izin aktivasi lokal.'
        $ui.Busy='issuing'
        Feedback 'Menyiapkan aktivasi lokal...' -Info
        UpdateControls
        $form.Refresh()
        try {
            Close-SetupSession
            $session.Clock=[Diagnostics.Stopwatch]::StartNew()
            $session.Process=Start-InitialSetupProcess
            $ui.Task=$session.Process.StandardOutput.ReadLineAsync()
            $ui.Clock=[Diagnostics.Stopwatch]::StartNew()
        } catch {
            $ui.Busy=''; $ui.Task=$null
            $countdown.Text='Tidak tersedia'
            Feedback 'Aktivasi belum tersedia. Pastikan layanan aktif, lalu buat kode baru.'
            UpdateControls
        }
    }
    function FinishView([bool]$Success) {
        $ui.Busy=''; $ui.Task=$null; $ui.Confirmed=$null
        $password.Clear(); $confirmation.Clear(); $session.State=$null
        $identityPage.Visible=$false; $securityPage.Visible=$false; $back.Visible=$false
        $ui.Complete=$Success; $ui.Uncertain=-not $Success
        $heading.Text=if ($Success) { 'Akun siap digunakan' } else { 'Periksa status penyiapan' }
        $subheading.Text=if ($Success) { 'Administrator pertama berhasil dibuat.' } else { 'Hasil pembuatan akun belum dapat dipastikan.' }
        $resultPanel=Panel $form 260 132 454 278 '#F0F5FA'
        if ($Success) {
            [void](Label $resultPanel 'Penyiapan selesai' 20 24 414 38 18 '#0A3E7F' -Bold)
            [void](Label $resultPanel 'Lembaga' 20 78 414 24 10 '#64748B')
            [void](Label $resultPanel $institution.Text.Trim() 20 105 414 43 13 '#1E293B' -Bold)
            [void](Label $resultPanel 'Email administrator' 20 153 414 24 10 '#64748B')
            [void](Label $resultPanel $email.Text.Trim() 20 180 414 40 12 '#1E293B' -Bold)
            [void](Label $resultPanel 'Buka NusaRiksa dan masuk dengan kata sandi baru.' 20 230 414 39 10 '#475569')
            $next.Text='Selesai'
            Feedback 'Data lembaga dan akun telah tersimpan.' -Info
        } else {
            [void](Label $resultPanel 'Jangan buat ulang akun dahulu' 20 24 414 60 17 '#0A3E7F' -Bold)
            [void](Label $resultPanel 'Tutup wizard ini, pastikan layanan berjalan, lalu buka Penyiapan Awal kembali untuk memeriksa apakah akun sudah dibuat. Data yang tersimpan tidak dihapus.' 20 105 414 140 11 '#475569')
            $next.Text='Tutup'
            $ui.Failed=$true
            Feedback ''
        }
        $resultPanel.BringToFront()
        UpdateControls
    }
    $back.Add_Click({
        if ($ui.Busy) { return }
        $ui.Step=1; $securityPage.Visible=$false; $identityPage.Visible=$true
        $heading.Text='Identitas lembaga'
        $subheading.Text='Masukkan informasi lembaga dan email untuk akun pertama.'
        $rail1.ForeColor=Color '#FFFFFF'; $rail2.ForeColor=Color '#8496AD'
        $back.Visible=$false; $next.Text='Lanjut'
        Feedback ''
        UpdateControls
        [void]$institution.Focus()
    })
    $authorize.Add_Click({
        if (Test-SetupExpired) { Feedback 'Aktivasi kedaluwarsa. Buat kode baru.'; return }
        $ui.Confirmed=$session.State.code
        $authorize.Text='Aktivasi dikonfirmasi'
        $activationHint.Text='Izin lokal dikonfirmasi. Kode bukan kata sandi dan hanya berlaku sekali.'
        Feedback ''
        UpdateControls
    })
    $renew.Add_Click({ if (-not $ui.Busy) { OpenActivation } })
    $password.Add_TextChanged({
        $size=[Text.Encoding]::UTF8.GetByteCount($password.Text)
        if ($size -ge 12 -and $size -le 1024) {
            $passwordHint.Text='Panjang minimum terpenuhi. Gunakan kata sandi yang unik.'
            $passwordHint.ForeColor=Color '#166534'
        } else {
            $passwordHint.Text='Minimal 12 karakter. Gunakan kata sandi yang unik.'
            $passwordHint.ForeColor=Color '#64748B'
        }
    })
    $next.Add_Click({
        if ($ui.Busy) { return }
        if ($ui.Complete -or $ui.Uncertain) { $form.Close(); return }
        if ($ui.Step -eq 1) {
            if ($institution.Text.Trim().Length -lt 2 -or $institution.Text -match '[\x00-\x1f]') {
                Feedback 'Masukkan nama lembaga yang valid.'; [void]$institution.Focus(); return
            }
            if ($email.Text.Trim() -notmatch '^[^\s@]+@[^\s@]+\.[^\s@]+$') {
                Feedback 'Masukkan alamat email administrator yang valid.'; [void]$email.Focus(); return
            }
            $ui.Step=2; $identityPage.Visible=$false; $securityPage.Visible=$true
            $securityPage.BringToFront()
            $heading.Text='Keamanan akun'
            $subheading.Text='Buat kata sandi dan konfirmasi aktivasi lokal.'
            $rail1.ForeColor=Color '#8CB9E2'; $rail2.ForeColor=Color '#FFFFFF'
            $back.Visible=$true; $next.Text='Buat akun'
            Feedback ''
            if (Test-SetupExpired) { OpenActivation } else { UpdateControls }
            [void]$password.Focus()
            return
        }
        if (Test-SetupExpired -or $ui.Confirmed -cne $session.State.code) {
            Feedback 'Konfirmasi aktivasi yang masih berlaku terlebih dahulu.'; return
        }
        $length=[Text.Encoding]::UTF8.GetByteCount($password.Text)
        if ($length -lt 12 -or $length -gt 1024 -or $password.Text -ceq $session.State.code) {
            Feedback 'Gunakan kata sandi baru minimal 12 karakter dan maksimal 1024 byte.'; [void]$password.Focus(); return
        }
        if ($password.Text -cne $confirmation.Text) {
            Feedback 'Kata sandi dan pengulangan belum sama.'; [void]$confirmation.Focus(); return
        }
        $ui.Busy='submitting'
        Feedback 'Membuat lembaga dan akun administrator dengan aman...' -Info
        UpdateControls
        try {
            $json=ConvertTo-Json -Compress -InputObject ([ordered]@{
                institutionName=$institution.Text.Trim();institutionKind=[string]$kind.SelectedItem
                email=$email.Text.Trim();password=$password.Text;confirmation=$confirmation.Text;code=$ui.Confirmed
            })
            $bytes=[Text.Encoding]::UTF8.GetBytes($json)
            try {
                $session.Process.StandardInput.WriteLine([Convert]::ToBase64String($bytes))
                $session.Process.StandardInput.Close()
            } finally {
                [Array]::Clear($bytes,0,$bytes.Length)
                $json=$null; $password.Clear(); $confirmation.Clear(); $ui.Confirmed=$null
            }
            $ui.Task=$session.Process.StandardOutput.ReadLineAsync()
            $ui.Clock=[Diagnostics.Stopwatch]::StartNew()
        } catch { FinishView $false }
    })
    $form.Add_FormClosing({
        param($sender,$eventArgs)
        if ($ui.Busy) { $eventArgs.Cancel=$true }
    })
    $timer=New-Object Windows.Forms.Timer
    $timer.Interval=250
    $timer.Add_Tick({
        if ($ui.Busy -eq 'issuing') {
            try {
                if ($ui.Task.IsCompleted) {
                    $session.State=$ui.Task.GetAwaiter().GetResult() | ConvertFrom-Json
                    $ui.Task=$null; $ui.Busy=''
                    if ($session.State.status -ceq 'configured') {
                        $ui.Complete=$true
                        Show-SetupMessage 'Administrator pertama sudah dibuat. Masuk menggunakan akun yang tersedia.'
                        $form.Close(); return
                    }
                    if ($session.State.status -cne 'ready' -or $session.State.code -cnotmatch '^[a-f0-9]{64}$') { throw 'Invalid setup state.' }
                    $activationHint.Text='Konfirmasi izin pembuatan akun. Kode sekali pakai dikelola secara lokal.'
                    Feedback ''
                    UpdateControls
                    if ($ui.Step -eq 1) { [void]$institution.Focus() }
                } elseif ($ui.Clock.Elapsed.TotalSeconds -ge 15) { throw 'Activation timeout.' }
            } catch {
                $ui.Busy=''; $ui.Task=$null; $session.State=$null
                $countdown.Text='Tidak tersedia'
                Feedback 'Aktivasi belum tersedia. Pastikan layanan aktif, lalu buat kode baru.'
                UpdateControls
            }
        } elseif ($ui.Busy -eq 'submitting') {
            try {
                if ($ui.Task.IsCompleted -and $session.Process.HasExited) {
                    $result=$ui.Task.GetAwaiter().GetResult() | ConvertFrom-Json
                    FinishView ($session.Process.ExitCode -eq 0 -and $result.status -ceq 'created')
                } elseif ($ui.Clock.Elapsed.TotalSeconds -ge 40) { FinishView $false }
            } catch { FinishView $false }
        } elseif ($ui.Step -eq 2 -and -not $ui.Complete -and -not $ui.Uncertain -and $session.State) {
            if (Test-SetupExpired) {
                $session.State=$null; $ui.Confirmed=$null
                $countdown.Text='Kedaluwarsa'; $authorize.Text='Konfirmasi aktivasi'
                $activationHint.Text='Kode tidak berlaku lagi. Buat kode baru tanpa mengulang isian.'
                Feedback 'Aktivasi kedaluwarsa. Klik Buat kode baru.'
                UpdateControls
            } else {
                $remaining=[int][Math]::Max(0,[Math]::Ceiling(600-$session.Clock.Elapsed.TotalSeconds))
                $countdown.Text=('Berlaku {0:D2}:{1:D2}' -f [int][Math]::Floor($remaining/60),($remaining % 60))
            }
        }
    })
    UpdateControls
    $timer.Start()
    $form.Add_Shown({ OpenActivation; if (-not $ui.Busy) { [void]$institution.Focus() } })
    [void]$form.ShowDialog()
    if ($ui.Failed) { exit 1 }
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
