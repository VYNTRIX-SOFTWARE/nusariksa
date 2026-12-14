// Included within [Code] by both installers. Only allowlisted stage text is
// rendered or logged. No child output, secrets, paths or fake percentage.
var
  WorkPage: TOutputMarqueeProgressWizardPage;
  WorkPageVisible: Boolean;

procedure BeginWorkPage(Title, Description, Stage: String);
begin
  WorkPageVisible := not WizardSilent();
  if WorkPageVisible then begin
    WorkPage := CreateOutputMarqueeProgressPage(Title, Description);
    WorkPage.SetText(Stage, 'Proses sedang berjalan. Jangan tutup installer atau matikan komputer.');
    WorkPage.Show;
    WorkPage.Animate;
  end;
end;

procedure EndWorkPage();
begin
  if WorkPageVisible then begin
    WorkPage.Hide;
    WorkPageVisible := False;
  end;
end;

procedure ShowWorkStage(Stage: String);
begin
  if WorkPageVisible then begin
    WorkPage.SetText(Stage, 'Proses sedang berjalan. Jangan tutup installer atau matikan komputer.');
    WorkPage.Animate;
  end;
end;

procedure OnWorkOutput(const S: String; const Error, FirstLine: Boolean);
var Caption: String;
begin
  if Error then exit;
  Caption := '';
  if S = 'NR_PROGRESS:reattach-retained-data' then Caption := 'Memeriksa data instalasi sebelumnya...'
  else if S = 'NR_PROGRESS:acl-secured' then Caption := 'Menyiapkan direktori dan hak akses...'
  else if S = 'NR_PROGRESS:initdb' then Caption := 'Menginisialisasi database PostgreSQL...'
  else if S = 'NR_PROGRESS:configure-database' then Caption := 'Mengatur keamanan dan koneksi database...'
  else if S = 'NR_PROGRESS:register-database-service' then Caption := 'Mendaftarkan layanan database Windows...'
  else if S = 'NR_PROGRESS:start-database-service' then Caption := 'Menjalankan dan memeriksa layanan database...'
  else if S = 'NR_PROGRESS:verify-retained-schema' then Caption := 'Memverifikasi skema dan data yang dipertahankan...'
  else if S = 'NR_PROGRESS:provision-database' then Caption := 'Menyiapkan tabel dan skema database...'
  else if S = 'NR_PROGRESS:configure-application' then Caption := 'Menyiapkan konfigurasi aplikasi...'
  else if S = 'NR_PROGRESS:register-application-service' then Caption := 'Mendaftarkan layanan aplikasi Windows...'
  else if S = 'NR_PROGRESS:start-application-service' then Caption := 'Menjalankan layanan aplikasi...'
  else if S = 'NR_PROGRESS:application-readiness' then Caption := 'Memeriksa kesiapan aplikasi dan database...'
  else if S = 'NR_PROGRESS:complete' then Caption := 'Menyelesaikan penyiapan layanan...'
  else if S = 'NR_PROGRESS:update-preflight' then Caption := 'Memeriksa instalasi dan kompatibilitas...'
  else if S = 'NR_PROGRESS:update-extract' then Caption := 'Mengekstrak dan memverifikasi paket pembaruan...'
  else if S = 'NR_PROGRESS:update-compatibility' then Caption := 'Memeriksa runtime dan integritas database...'
  else if S = 'NR_PROGRESS:update-stop' then Caption := 'Menghentikan layanan dengan aman...'
  else if S = 'NR_PROGRESS:update-backup' then Caption := 'Membuat dan memverifikasi backup data lokal...'
  else if S = 'NR_PROGRESS:update-swap' then Caption := 'Mengganti komponen aplikasi...'
  else if S = 'NR_PROGRESS:update-verify' then Caption := 'Menjalankan layanan dan memeriksa kesiapan...'
  else if S = 'NR_PROGRESS:update-rollback' then Caption := 'Memulihkan komponen aplikasi sebelumnya...'
  else if S = 'NR_PROGRESS:update-finalize' then Caption := 'Menyelesaikan transaksi pembaruan...';
  if Caption <> '' then begin
    Log(S);
    ShowWorkStage(Caption);
  end;
end;
