#ifndef StageDir
  #error StageDir required
#endif
#ifndef OutputPath
  #error OutputPath required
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
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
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
Source: "{#StageDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs
[Icons]
Name: "{autoprograms}\NusaRiksa"; Filename: "http://localhost:3000"
Name: "{autodesktop}\NusaRiksa"; Filename: "http://localhost:3000"
[Code]
var ProvisionFailed: Boolean;
function InitializeSetup(): Boolean;
begin
  Result := not DirExists(ExpandConstant('{commonappdata}\NusaRiksa'))
    and not DirExists(ExpandConstant('{autopf}\NusaRiksa'))
    and not RegKeyExists(HKLM, 'SYSTEM\CurrentControlSet\Services\NusaRiksa-Database')
    and not RegKeyExists(HKLM, 'SYSTEM\CurrentControlSet\Services\NusaRiksa-Application');
  if not Result then
    SuppressibleMsgBox('Instalasi atau data NusaRiksa sebelumnya ditemukan. Instalasi baru dibatalkan untuk melindungi data.', mbError, MB_OK, IDOK);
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
  if CurStep = ssPostInstall then
    if not RunLocalScript('install.ps1') then begin
      ProvisionFailed := True;
      RaiseException('Penyiapan layanan gagal. Data yang terbentuk tidak dihapus.');
    end;
end;
function GetCustomSetupExitCode(): Integer;
begin
  Result := 0;
  if ProvisionFailed then Result := 20;
end;
function InitializeUninstall(): Boolean;
begin
  Result := RunLocalScript('uninstall.ps1');
  if not Result then
    SuppressibleMsgBox('Layanan tidak dapat dihentikan dengan aman. Penghapusan program dibatalkan.', mbError, MB_OK, IDOK);
end;
