#ifndef StageDir
  #error StageDir required
#endif
#ifndef OutputPath
  #error OutputPath required
#endif
#ifndef WebView2Sha256
  #error WebView2Sha256 required
#endif
[Setup]
AppId=NusaRiksa
AppName=NusaRiksa (Evaluasi)
AppVersion=0.1.0-beta.1
AppPublisher=VYNTRIX
DefaultDirName={autopf}\NusaRiksa
DisableDirPage=yes
UsePreviousAppDir=no
DisableProgramGroupPage=yes
PrivilegesRequired=admin
ArchitecturesAllowed=x64os
ArchitecturesInstallIn64BitMode=x64os
MinVersion=10.0.19045
OutputDir={#OutputPath}
OutputBaseFilename=NusaRiksa-Setup-x64-evaluation
Compression=lzma2/fast
SolidCompression=yes
WizardStyle=modern
WizardSizePercent=120
DisableWelcomePage=no
SetupIconFile=..\..\desktop\icons\icon.ico
WizardImageFile=branding\wizard.bmp
WizardSmallImageFile=branding\header.bmp
WizardImageBackColor=$321B0B
WizardSmallImageBackColor=clWhite
UninstallDisplayIcon={app}\nusariksa.ico
LicenseFile={#StageDir}\application\LISENSI-PENGGUNA.txt
CloseApplications=no
RestartApplications=no
[Messages]
ClickNext=Klik Lanjut untuk melanjutkan, atau Batal untuk keluar dari instalasi.
WelcomeLabel1=Instalasi NusaRiksa
WelcomeLabel2=Pasang aplikasi dan pilih jenis instalasi sesuai kebutuhan. Untuk pemasangan baru, siapkan akun administrator setelah layanan selesai dipasang.
SetupAppTitle=Instalasi
SetupWindowTitle=Instalasi - %1
WizardLicense=Ketentuan Penggunaan
LicenseLabel=Baca ringkasan ketentuan sebelum melanjutkan.
LicenseLabel3=Ringkasan berikut membantu Anda memahami lisensi NusaRiksa. Lisensi lengkap tetap disertakan.
LicenseAccepted=Saya &menyetujui ketentuan lisensi
LicenseNotAccepted=Saya &tidak menyetujui ketentuan lisensi
ButtonBack=< &Kembali
ButtonNext=&Lanjut >
ButtonInstall=&Pasang
ButtonCancel=Batal
ButtonFinish=&Selesai
WizardReady=Siap Memasang
ReadyLabel1=Instalasi siap memasang [name] pada komputer Anda.
ReadyLabel2a=Klik Pasang untuk melanjutkan, atau Kembali untuk meninjau pengaturan.
ReadyLabel2b=Klik Pasang untuk melanjutkan.
WizardPreparing=Menyiapkan Instalasi
PreparingDesc=Instalasi sedang menyiapkan [name].
WizardInstalling=Memasang Aplikasi
InstallingLabel=Mohon tunggu selama [name] dipasang.
FinishedHeadingLabel=Instalasi [name] Selesai
FinishedLabelNoIcons=[name] telah dipasang.
FinishedLabel=[name] telah dipasang. Untuk Standalone dan Server baru, buat akun administrator pertama melalui pilihan di bawah.
ClickFinish=Klik Selesai untuk menutup installer.
[Files]
Source: "..\..\desktop\icons\icon.ico"; DestDir: "{app}"; DestName: "nusariksa.ico"; Flags: ignoreversion
Source: "{#StageDir}\tools\repair-preflight.ps1"; Flags: dontcopy
Source: "{#StageDir}\tools\archive-orphan.ps1"; Flags: dontcopy
Source: "{#StageDir}\tools\common.ps1"; Flags: dontcopy
Source: "{#StageDir}\tools\server-firewall.ps1"; Flags: dontcopy
Source: "{#StageDir}\MicrosoftEdgeWebView2RuntimeInstallerX64.exe"; Flags: dontcopy
Source: "{#StageDir}\NusaRiksa.exe"; DestDir: "{app}"; Flags: ignoreversion; Check: HasDesktop
Source: "{#StageDir}\NusaRiksaManager.exe"; DestDir: "{app}"; Flags: ignoreversion; Check: HasServer
Source: "{#StageDir}\application\LICENSE"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#StageDir}\application\LISENSI-PENGGUNA.txt"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#StageDir}\application\NOTICE.md"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#StageDir}\application\TRADEMARKS.md"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#StageDir}\mode-standalone.txt"; DestDir: "{app}"; DestName: "installation-mode.txt"; Flags: ignoreversion; Check: IsStandalone
Source: "{#StageDir}\mode-server.txt"; DestDir: "{app}"; DestName: "installation-mode.txt"; Flags: ignoreversion; Check: IsServer
Source: "{#StageDir}\mode-client.txt"; DestDir: "{app}"; DestName: "installation-mode.txt"; Flags: ignoreversion; Check: IsClient
Source: "{tmp}\client-origin.txt"; DestDir: "{app}"; Flags: external ignoreversion; Check: IsClient
Source: "{#StageDir}\runtime\*"; DestDir: "{app}\runtime"; Flags: ignoreversion recursesubdirs createallsubdirs; Check: HasServer
Source: "{#StageDir}\postgresql\*"; DestDir: "{app}\postgresql"; Flags: ignoreversion recursesubdirs createallsubdirs; Check: HasServer
Source: "{#StageDir}\application\*"; DestDir: "{app}\application"; Flags: ignoreversion recursesubdirs createallsubdirs; Check: HasServer
Source: "{#StageDir}\services\*"; DestDir: "{app}\services"; Flags: ignoreversion recursesubdirs createallsubdirs; Check: HasServer
Source: "{#StageDir}\tools\*"; DestDir: "{app}\tools"; Flags: ignoreversion recursesubdirs createallsubdirs; Check: HasServer
[Registry]
Root: HKLM64; Subkey: "Software\VYNTRIX\NusaRiksa"; ValueType: string; ValueName: "InstallMode"; ValueData: "{code:InstallModeValue}"; Flags: uninsdeletevalue uninsdeletekeyifempty
[Icons]
Name: "{autoprograms}\NusaRiksa"; Filename: "{app}\NusaRiksa.exe"; Check: HasDesktop
Name: "{autoprograms}\NusaRiksa Manager"; Filename: "{app}\NusaRiksaManager.exe"; Check: HasServer
Name: "{autodesktop}\NusaRiksa"; Filename: "{app}\NusaRiksa.exe"; Check: HasDesktop
Name: "{autoprograms}\Penyiapan Awal NusaRiksa"; Filename: "{sys}\WindowsPowerShell\v1.0\powershell.exe"; Parameters: "-NoProfile -STA -WindowStyle Hidden -ExecutionPolicy Bypass -File ""{app}\tools\bootstrap-wizard.ps1"""; IconFilename: "{app}\nusariksa.ico"; Check: HasServer
[Run]
Filename: "{sys}\WindowsPowerShell\v1.0\powershell.exe"; Parameters: "-NoProfile -STA -WindowStyle Hidden -ExecutionPolicy Bypass -File ""{app}\tools\bootstrap-wizard.ps1"""; Description: "Buat akun administrator pertama"; Flags: postinstall nowait skipifsilent runascurrentuser; Check: OfferInitialSetup
[Code]
var
  ProvisionFailed: Boolean;
  ModePage, ServerDesktopPage: TInputOptionWizardPage;
  InitialMode: Integer;
  ClientAddressPage: TInputQueryWizardPage;
  InitialClientAddress: String;
  InitialServerDesktop: Boolean;
  ReattachRequested, RepairRequested, RepairPrepared, ArchiveRequested, ArchivePrepared: Boolean;

#include "wizard-progress.iss"

function IsStandalone(): Boolean;
begin
  Result := ModePage.SelectedValueIndex = 0;
end;
function IsServer(): Boolean;
begin
  Result := ModePage.SelectedValueIndex = 1;
end;
function IsClient(): Boolean;
begin
  Result := ModePage.SelectedValueIndex = 2;
end;
function HasServer(): Boolean;
begin
  Result := not IsClient();
end;
function OfferInitialSetup(): Boolean;
begin
  Result := HasServer() and not RepairRequested and not ReattachRequested and not ProvisionFailed;
end;
function HasDesktop(): Boolean;
begin
  Result := IsStandalone() or IsClient() or
    (IsServer() and (ServerDesktopPage.SelectedValueIndex = 1));
end;
function InstallModeValue(Param: String): String;
begin
  if IsStandalone() then Result := 'standalone'
  else if IsServer() then Result := 'server'
  else if IsClient() then Result := 'client'
  else RaiseException('Jenis instalasi tidak valid.');
end;

function RepairCandidate(): Boolean;
begin
  Result := DirExists(ExpandConstant('{autopf}\NusaRiksa')) and
    DirExists(ExpandConstant('{commonappdata}\NusaRiksa')) and
    FileExists(ExpandConstant('{autopf}\NusaRiksa\installation-mode.txt')) and
    FileExists(ExpandConstant('{commonappdata}\NusaRiksa\installation-status.txt')) and
    not RegKeyExists(HKLM, 'SYSTEM\CurrentControlSet\Services\NusaRiksa-Database') and
    not RegKeyExists(HKLM, 'SYSTEM\CurrentControlSet\Services\NusaRiksa-Application');
end;

function OrphanCandidate(): Boolean;
begin
  Result := DirExists(ExpandConstant('{commonappdata}\NusaRiksa')) and
    not DirExists(ExpandConstant('{autopf}\NusaRiksa')) and
    not FileExists(ExpandConstant('{autopf}\NusaRiksa')) and
    not RegKeyExists(HKLM64, 'Software\VYNTRIX\NusaRiksa') and
    not RegKeyExists(HKLM, 'SYSTEM\CurrentControlSet\Services\NusaRiksa-Database') and
    not RegKeyExists(HKLM, 'SYSTEM\CurrentControlSet\Services\NusaRiksa-Application') and
    not FileExists(ExpandConstant('{commonappdata}\NusaRiksa\admin\retained-installation.json'));
end;

function HasCollision(): Boolean;
begin
  if RepairRequested then begin
    Result := (not RepairPrepared and not RepairCandidate()) or
      RegKeyExists(HKLM, 'SYSTEM\CurrentControlSet\Services\NusaRiksa-Database') or
      RegKeyExists(HKLM, 'SYSTEM\CurrentControlSet\Services\NusaRiksa-Application');
    exit;
  end;
  Result := (not ReattachRequested and not (ArchiveRequested and OrphanCandidate()) and DirExists(ExpandConstant('{commonappdata}\NusaRiksa')))
    or FileExists(ExpandConstant('{commonappdata}\NusaRiksa'))
    or DirExists(ExpandConstant('{autopf}\NusaRiksa'))
    or FileExists(ExpandConstant('{autopf}\NusaRiksa'))
    or RegValueExists(HKLM64, 'Software\VYNTRIX\NusaRiksa', 'InstallMode')
    or RegKeyExists(HKLM, 'SYSTEM\CurrentControlSet\Services\NusaRiksa-Database')
    or RegKeyExists(HKLM, 'SYSTEM\CurrentControlSet\Services\NusaRiksa-Application');
end;

function InitializeSetup(): Boolean;
var I, PriorMode: Integer; Arg: String; SeenMode: Boolean; Marker: AnsiString;
begin
  Result := False;
  InitialMode := 0;
  InitialServerDesktop := False;
  InitialClientAddress := '';
  SeenMode := False;
  ReattachRequested := False;
  RepairRequested := False;
  RepairPrepared := False;
  ArchiveRequested := False;
  ArchivePrepared := False;
  for I := 1 to ParamCount do begin
    Arg := Lowercase(ParamStr(I));
    if Pos('/mode=', Arg) = 1 then begin
      if SeenMode then begin
        Log('Duplicate installation mode.');
        exit;
      end;
      SeenMode := True;
      if Arg = '/mode=standalone' then InitialMode := 0
      else if Arg = '/mode=server' then InitialMode := 1
      else if Arg = '/mode=client' then InitialMode := 2
      else begin
        Log('Invalid installation mode.');
        exit;
      end;
    end;
    if Pos('/serverurl=', Arg) = 1 then begin
      if InitialClientAddress <> '' then exit;
      InitialClientAddress := Copy(ParamStr(I), 12, Length(ParamStr(I)));
      if InitialClientAddress = '' then exit;
    end;
    if Arg = '/serverdesktop' then InitialServerDesktop := True;
    if Arg = '/archiveolddata' then begin
      if ArchiveRequested then exit;
      ArchiveRequested := True;
    end;
    if Arg = '/repair' then begin
      if RepairRequested then exit;
      RepairRequested := True;
    end;
    if Arg = '/reattach' then begin
      if ReattachRequested then exit;
      ReattachRequested := True;
    end;
  end;
  if (RepairRequested and ReattachRequested) or
     (ArchiveRequested and (RepairRequested or ReattachRequested)) then exit;
  if not RepairRequested and not ReattachRequested and OrphanCandidate() then begin
    if not ArchiveRequested and not WizardSilent() then
      ArchiveRequested := SuppressibleMsgBox(
        'Data NusaRiksa lama masih tersimpan, tetapi program sudah dihapus. Arsipkan data lama dan mulai instalasi baru? Data lama tidak dihapus dan tidak otomatis dipulihkan. Pilih Tidak untuk membatalkan.',
        mbConfirmation, MB_YESNO or MB_DEFBUTTON2, IDNO) = IDYES;
  end else if ArchiveRequested then exit;
  if not ReattachRequested and RepairCandidate() then begin
    if not LoadStringFromFile(ExpandConstant('{autopf}\NusaRiksa\installation-mode.txt'), Marker) then exit;
    if String(Marker) = 'standalone' then PriorMode := 0
    else if String(Marker) = 'server' then PriorMode := 1
    else exit;
    if SeenMode and (InitialMode <> PriorMode) then exit;
    if not RepairRequested and not WizardSilent() then
      RepairRequested := SuppressibleMsgBox(
        'Instalasi sebelumnya ditemukan dan layanan tidak aktif. Coba Perbaiki (Repair) dengan mempertahankan database dan konfigurasi? Pilih Tidak untuk membatalkan.',
        mbConfirmation, MB_YESNO or MB_DEFBUTTON2, IDNO) = IDYES;
    if RepairRequested then begin
      InitialMode := PriorMode;
      InitialServerDesktop := (PriorMode = 1) and FileExists(ExpandConstant('{autopf}\NusaRiksa\NusaRiksa.exe'));
    end;
  end else if RepairRequested then exit;
  if InitialServerDesktop and (InitialMode <> 1) then begin
    Log('/SERVERDESKTOP requires /MODE=server.');
    exit;
  end;
  if ReattachRequested then begin
    if not SeenMode or (InitialMode = 2) then exit;
    if not FileExists(ExpandConstant('{commonappdata}\NusaRiksa\admin\retained-installation.json')) then exit;
  end;
  Result := not HasCollision();
  if not Result then
    SuppressibleMsgBox('Instalasi atau data NusaRiksa sebelumnya ditemukan. Instalasi baru dibatalkan untuk melindungi data.', mbError, MB_OK, IDOK);
end;

procedure InitializeWizard();
begin
  ModePage := CreateInputOptionPage(wpWelcome, 'Pilih jenis instalasi',
    'Pilih lokasi aplikasi dan database.',
    'Jenis instalasi:', True, False);
  ModePage.Add('Standalone - aplikasi dan database di komputer ini');
  ModePage.Add('Server - database dan layanan aplikasi pusat');
  ModePage.Add('Client - akses ke server NusaRiksa');
  ModePage.SelectedValueIndex := InitialMode;
  ServerDesktopPage := CreateInputOptionPage(ModePage.ID, 'Aplikasi desktop pada server',
    'Pasang aplikasi desktop bila server juga digunakan sebagai workstation.',
    'Komponen desktop:', True, False);
  ServerDesktopPage.Add('Tanpa aplikasi desktop');
  ServerDesktopPage.Add('Sertakan aplikasi desktop');
  if InitialServerDesktop then ServerDesktopPage.SelectedValueIndex := 1
  else ServerDesktopPage.SelectedValueIndex := 0;
  ClientAddressPage := CreateInputQueryPage(ServerDesktopPage.ID, 'Alamat server NusaRiksa',
    'Hubungkan komputer ini ke server lembaga.',
    'Masukkan alamat HTTPS yang diberikan administrator TI. Alamat disimpan saat instalasi; aplikasi akan terhubung otomatis saat dibuka.');
  ClientAddressPage.Add('Alamat HTTPS server:', False);
  ClientAddressPage.Values[0] := InitialClientAddress;
end;

function ShouldSkipPage(PageID: Integer): Boolean;
begin
  Result := ((PageID = ClientAddressPage.ID) and not IsClient()) or
    ((PageID = ServerDesktopPage.ID) and not IsServer()) or
    (RepairRequested and ((PageID = ModePage.ID) or (PageID = ServerDesktopPage.ID)));
end;

function ValidClientAddress(Raw: String): Boolean;
var Host, PortText: String; I, Colon, PortNumber: Integer; C: Char;
begin
  Result := False;
  Raw := Trim(Raw);
  if (Length(Raw) < 9) or (Length(Raw) > 512) or (Lowercase(Copy(Raw, 1, 8)) <> 'https://') then exit;
  Host := Copy(Raw, 9, Length(Raw));
  if Copy(Host, Length(Host), 1) = '/' then Delete(Host, Length(Host), 1);
  Colon := Pos(':', Host);
  if Colon > 0 then begin
    PortText := Copy(Host, Colon + 1, Length(Host));
    if PortText = '' then exit;
    for I := 1 to Length(PortText) do
      if (PortText[I] < '0') or (PortText[I] > '9') then exit;
    PortNumber := StrToIntDef(PortText, 0);
    if (PortNumber < 1) or (PortNumber > 65535) then exit;
    Host := Copy(Host, 1, Colon - 1);
  end;
  if Host = '' then exit;
  for I := 1 to Length(Host) do begin
    C := Host[I];
    if not (((C >= 'a') and (C <= 'z')) or ((C >= 'A') and (C <= 'Z')) or
      ((C >= '0') and (C <= '9')) or (C = '-') or (C = '.')) then exit;
  end;
  Host := Lowercase(Host);
  if (Host[1] = '.') or (Host[Length(Host)] = '.') or (Pos('..', Host) > 0) or
    (Host = 'localhost') or (Copy(Host, Length(Host)-9, 10) = '.localhost') then exit;
  Result := True;
end;

function NextButtonClick(CurPageID: Integer): Boolean;
begin
  Result := True;
  if (CurPageID = ClientAddressPage.ID) and not ValidClientAddress(ClientAddressPage.Values[0]) then begin
    Result := False;
    SuppressibleMsgBox('Masukkan alamat HTTPS server yang valid, tanpa path atau kredensial. Contoh: https://server.lembaga.id:8443', mbError, MB_OK, IDOK);
  end;
end;

function RuntimeAvailable(): Boolean;
var RuntimeVersion: String;
begin
  RuntimeVersion := '';
  Result := RegQueryStringValue(HKLM32,
    'SOFTWARE\Microsoft\EdgeUpdate\Clients\{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}',
    'pv', RuntimeVersion);
  Result := Result and (RuntimeVersion <> '') and (RuntimeVersion <> '0.0.0.0');
end;

function PrepareArchive(): String;
var ExitCode: Integer;
begin
  Result := '';
  if not ArchiveRequested or ArchivePrepared then exit;
  if not OrphanCandidate() then begin
    Result := 'Kondisi data lama berubah. Instalasi dibatalkan.';
    exit;
  end;
  ShowWorkStage('Mengarsipkan data instalasi sebelumnya dengan aman...');
  ExtractTemporaryFile('archive-orphan.ps1');
  ExtractTemporaryFile('common.ps1');
  ExtractTemporaryFile('server-firewall.ps1');
  if not Exec(ExpandConstant('{sys}\WindowsPowerShell\v1.0\powershell.exe'),
      '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' + ExpandConstant('{tmp}\archive-orphan.ps1') + '"',
      ExpandConstant('{tmp}'), SW_HIDE, ewWaitUntilTerminated, ExitCode) then begin
    Result := 'Pengarsipan data lama tidak dapat dijalankan.';
    exit;
  end;
  if ExitCode <> 0 then begin
    Result := 'Data lama tidak dapat diarsipkan dengan aman. Hubungi administrator. Data tidak dihapus.';
    exit;
  end;
  ArchivePrepared := True;
end;

function PrepareRepair(): String;
var ExitCode: Integer;
begin
  Result := '';
  if ArchiveRequested then begin
    Result := PrepareArchive();
    exit;
  end;
  if not RepairRequested or RepairPrepared then exit;
  ShowWorkStage('Memeriksa kelayakan perbaikan instalasi...');
  ExtractTemporaryFile('repair-preflight.ps1');
  ExtractTemporaryFile('common.ps1');
  ExtractTemporaryFile('server-firewall.ps1');
  if not Exec(ExpandConstant('{sys}\WindowsPowerShell\v1.0\powershell.exe'),
      '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' + ExpandConstant('{tmp}\repair-preflight.ps1') + '" -Mode ' + InstallModeValue(''),
      ExpandConstant('{tmp}'), SW_HIDE, ewWaitUntilTerminated, ExitCode) then begin
    Result := 'Pemeriksaan Repair tidak dapat dijalankan.';
    exit;
  end;
  if ExitCode <> 0 then begin
    Result := 'Data belum memenuhi syarat Repair otomatis. Data tidak dihapus. Hubungi administrator.';
    exit;
  end;
  RepairPrepared := True;
end;

function PrepareLocalPrerequisites(): String;
var Installer: String; ExitCode: Integer;
begin
  Result := '';
  if IsClient() then begin
    if not ValidClientAddress(ClientAddressPage.Values[0]) then begin
      Result := 'Alamat HTTPS server wajib diisi untuk instalasi Client.';
      exit;
    end;
    if not SaveStringToFile(ExpandConstant('{tmp}\client-origin.txt'), AnsiString(Trim(ClientAddressPage.Values[0])), False) then begin
      Result := 'Alamat server tidak dapat disimpan.';
      exit;
    end;
  end;
  if ReattachRequested and ((ModePage.SelectedValueIndex <> InitialMode) or IsClient()) then begin
    Result := 'Mode pemasangan ulang harus sama dengan mode data yang dipertahankan.';
    exit;
  end;
  if HasCollision() then begin
    Result := 'Instalasi atau data NusaRiksa sebelumnya ditemukan.';
    exit;
  end;
  if RuntimeAvailable() then begin
    Result := PrepareRepair();
    exit;
  end;
  ShowWorkStage('Menyiapkan paket WebView2 Runtime...');
  ExtractTemporaryFile('MicrosoftEdgeWebView2RuntimeInstallerX64.exe');
  Installer := ExpandConstant('{tmp}\MicrosoftEdgeWebView2RuntimeInstallerX64.exe');
  if Lowercase(GetSHA256OfFile(Installer)) <> Lowercase('{#WebView2Sha256}') then begin
    Result := 'Checksum paket WebView2 tidak sesuai.';
    exit;
  end;
  ShowWorkStage('Memasang WebView2 Runtime...');
  if not Exec(Installer, '/silent /install', ExpandConstant('{tmp}'),
      SW_HIDE, ewWaitUntilTerminated, ExitCode) then begin
    Result := 'Installer WebView2 tidak dapat dijalankan.';
    exit;
  end;
  Log('WebView2 offline installer exit code: ' + IntToStr(ExitCode));
  if (ExitCode <> 0) and (ExitCode <> -2147219416) and (ExitCode <> -2147219187) then begin
    Result := 'Pemasangan WebView2 gagal.';
    exit;
  end;
  if not RuntimeAvailable() then
    Result := 'WebView2 Runtime per-machine belum tersedia.'
  else
    Result := PrepareRepair();
end;

function PrepareToInstall(var NeedsRestart: Boolean): String;
begin
  BeginWorkPage('Menyiapkan instalasi', 'Memeriksa prasyarat sebelum memasang aplikasi.',
    'Memeriksa lingkungan Windows dan instalasi sebelumnya...');
  try
    Result := PrepareLocalPrerequisites();
  finally
    EndWorkPage();
  end;
end;

function RunProvisionScript(Name: String): Boolean;
var ExitCode: Integer;
begin
  Result := ExecAndLogOutput(ExpandConstant('{sys}\WindowsPowerShell\v1.0\powershell.exe'),
    '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' + ExpandConstant('{app}\tools\') + Name + '"',
    ExpandConstant('{app}'), SW_HIDE, ewWaitUntilTerminated, ExitCode, @OnWorkOutput);
  if Result then begin
    Log('NusaRiksa script ' + Name + ' exit code: ' + IntToStr(ExitCode));
    Result := ExitCode = 0;
  end else
    Log('NusaRiksa script could not start: ' + Name);
end;

procedure CurInstallProgressChanged(CurProgress, MaxProgress: Integer);
var Percent: Integer;
begin
  if not WizardSilent() and (MaxProgress > 0) and not WorkPageVisible then begin
    Percent := Round((CurProgress / MaxProgress) * 100);
    if HasServer() then
      WizardForm.PageDescriptionLabel.Caption := 'Tahap 1 dari 2 - Pemasangan berkas: ' + IntToStr(Percent) + '%'
    else
      WizardForm.PageDescriptionLabel.Caption := 'Pemasangan berkas: ' + IntToStr(Percent) + '%';
  end;
end;

function RunLocalScript(Name: String): Boolean;
var ExitCode: Integer;
begin
  Result := Exec(ExpandConstant('{sys}\WindowsPowerShell\v1.0\powershell.exe'),
    '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' + ExpandConstant('{app}\tools\') + Name + '"',
    ExpandConstant('{app}'), SW_HIDE, ewWaitUntilTerminated, ExitCode);
  if Result then begin
    Log('NusaRiksa script ' + Name + ' exit code: ' + IntToStr(ExitCode));
    Result := ExitCode = 0;
  end else
    Log('NusaRiksa script could not start: ' + Name);
end;

procedure CurStepChanged(CurStep: TSetupStep);
begin
  if (CurStep = ssPostInstall) and HasServer() then begin
    BeginWorkPage('Menyiapkan layanan NusaRiksa', 'Tahap 2 dari 2 - Penyiapan database dan layanan aplikasi.',
      'Memulai penyiapan layanan...');
    try
      if RepairRequested then
        ProvisionFailed := not RunProvisionScript('repair.ps1')
      else if ReattachRequested then
        ProvisionFailed := not RunProvisionScript('reattach.ps1')
      else
        ProvisionFailed := not RunProvisionScript('install.ps1');
    finally
      EndWorkPage();
    end;
    if ProvisionFailed then
      RaiseException('Penyiapan layanan gagal. Data dipertahankan. Jalankan kembali installer untuk mencoba Repair jika tersedia.');
  end;
end;

function GetCustomSetupExitCode(): Integer;
begin
  Result := 0;
  if ProvisionFailed then Result := 20;
end;

function InitializeUninstall(): Boolean;
var Mode: String; Marker: AnsiString;
begin
  Result := False;
  if not RegQueryStringValue(HKLM64, 'Software\VYNTRIX\NusaRiksa', 'InstallMode', Mode) then exit;
  if not LoadStringFromFile(ExpandConstant('{app}\installation-mode.txt'), Marker) then exit;
  if String(Marker) <> Mode then exit;
  if Mode = 'client' then begin
    Result := True;
    exit;
  end;
  if (Mode <> 'standalone') and (Mode <> 'server') then exit;
  Result := RunLocalScript('uninstall.ps1');
  if not Result then
    SuppressibleMsgBox('Layanan tidak dapat dihentikan dengan aman. Penghapusan program dibatalkan.', mbError, MB_OK, IDOK);
end;
