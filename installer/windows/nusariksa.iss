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
LicenseFile={#StageDir}\application\LICENSE
CloseApplications=no
RestartApplications=no
[Files]
Source: "{#StageDir}\MicrosoftEdgeWebView2RuntimeInstallerX64.exe"; Flags: dontcopy
Source: "{#StageDir}\NusaRiksa.exe"; DestDir: "{app}"; Flags: ignoreversion; Check: HasDesktop
Source: "{#StageDir}\NusaRiksaManager.exe"; DestDir: "{app}"; Flags: ignoreversion; Check: HasServer
Source: "{#StageDir}\application\LICENSE"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#StageDir}\application\NOTICE.md"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#StageDir}\application\TRADEMARKS.md"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#StageDir}\mode-standalone.txt"; DestDir: "{app}"; DestName: "installation-mode.txt"; Flags: ignoreversion; Check: IsStandalone
Source: "{#StageDir}\mode-server.txt"; DestDir: "{app}"; DestName: "installation-mode.txt"; Flags: ignoreversion; Check: IsServer
Source: "{#StageDir}\mode-client.txt"; DestDir: "{app}"; DestName: "installation-mode.txt"; Flags: ignoreversion; Check: IsClient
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
[Code]
var
  ProvisionFailed: Boolean;
  ModePage, ServerDesktopPage: TInputOptionWizardPage;
  InitialMode: Integer;
  InitialServerDesktop: Boolean;
  ReattachRequested: Boolean;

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

function HasCollision(): Boolean;
begin
  Result := (not ReattachRequested and DirExists(ExpandConstant('{commonappdata}\NusaRiksa')))
    or FileExists(ExpandConstant('{commonappdata}\NusaRiksa'))
    or DirExists(ExpandConstant('{autopf}\NusaRiksa'))
    or FileExists(ExpandConstant('{autopf}\NusaRiksa'))
    or RegValueExists(HKLM64, 'Software\VYNTRIX\NusaRiksa', 'InstallMode')
    or RegKeyExists(HKLM, 'SYSTEM\CurrentControlSet\Services\NusaRiksa-Database')
    or RegKeyExists(HKLM, 'SYSTEM\CurrentControlSet\Services\NusaRiksa-Application');
end;

function InitializeSetup(): Boolean;
var I: Integer; Arg: String; SeenMode: Boolean;
begin
  Result := False;
  InitialMode := 0;
  InitialServerDesktop := False;
  SeenMode := False;
  ReattachRequested := False;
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
    if Arg = '/serverdesktop' then InitialServerDesktop := True;
    if Arg = '/reattach' then begin
      if ReattachRequested then exit;
      ReattachRequested := True;
    end;
  end;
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
    'Sesuaikan dengan penggunaan NusaRiksa di lembaga Anda.',
    'Pilih salah satu jenis instalasi:', True, False);
  ModePage.Add('Standalone - aplikasi dan database pada satu komputer');
  ModePage.Add('Server - layanan pusat untuk jaringan lokal');
  ModePage.Add('Client - aplikasi desktop yang terhubung ke server');
  ModePage.SelectedValueIndex := InitialMode;
  ServerDesktopPage := CreateInputOptionPage(ModePage.ID, 'Aplikasi desktop pada server',
    'Pilih komponen tambahan untuk komputer server.',
    'Server dapat berjalan tanpa aplikasi desktop:', True, False);
  ServerDesktopPage.Add('Tanpa aplikasi desktop');
  ServerDesktopPage.Add('Sertakan aplikasi desktop');
  if InitialServerDesktop then ServerDesktopPage.SelectedValueIndex := 1
  else ServerDesktopPage.SelectedValueIndex := 0;
end;

function ShouldSkipPage(PageID: Integer): Boolean;
begin
  Result := (PageID = ServerDesktopPage.ID) and not IsServer();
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

function PrepareToInstall(var NeedsRestart: Boolean): String;
var Installer: String; ExitCode: Integer;
begin
  Result := '';
  if ReattachRequested and ((ModePage.SelectedValueIndex <> InitialMode) or IsClient()) then begin
    Result := 'Mode pemasangan ulang harus sama dengan mode data yang dipertahankan.';
    exit;
  end;
  if HasCollision() then begin
    Result := 'Instalasi atau data NusaRiksa sebelumnya ditemukan.';
    exit;
  end;
  if RuntimeAvailable() then exit;
  ExtractTemporaryFile('MicrosoftEdgeWebView2RuntimeInstallerX64.exe');
  Installer := ExpandConstant('{tmp}\MicrosoftEdgeWebView2RuntimeInstallerX64.exe');
  if Lowercase(GetSHA256OfFile(Installer)) <> Lowercase('{#WebView2Sha256}') then begin
    Result := 'Checksum paket WebView2 tidak sesuai.';
    exit;
  end;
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
    Result := 'WebView2 Runtime per-machine belum tersedia.';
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
    if ReattachRequested then
      ProvisionFailed := not RunLocalScript('reattach.ps1')
    else
      ProvisionFailed := not RunLocalScript('install.ps1');
    if ProvisionFailed then
      RaiseException('Penyiapan layanan gagal. Data yang terbentuk tidak dihapus.');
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
