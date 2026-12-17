#ifndef Payload
  #error Payload required
#endif
#ifndef PayloadSha256
  #error PayloadSha256 required
#endif
#ifndef OutputPath
  #error OutputPath required
#endif
[Setup]
AppId=NusaRiksaEvaluationUpdate
AppName=NusaRiksa Update (Evaluasi)
AppVersion=0.1.0-beta.1
AppPublisher=VYNTRIX
CreateAppDir=no
Uninstallable=no
PrivilegesRequired=admin
ArchitecturesAllowed=x64os
ArchitecturesInstallIn64BitMode=x64os
MinVersion=10.0.19045
OutputDir={#OutputPath}
OutputBaseFilename=NusaRiksa-Update-x64-evaluation
Compression=lzma2/fast
SolidCompression=yes
WizardStyle=modern
DisableWelcomePage=no
DisableReadyPage=yes
SetupIconFile=..\..\desktop\icons\icon.ico
CloseApplications=no
RestartApplications=no
[Messages]
ClickNext=Klik Lanjut untuk melanjutkan, atau Batal untuk keluar dari instalasi.
WelcomeLabel1=Pembaruan NusaRiksa
WelcomeLabel2=Tutup aplikasi NusaRiksa dan Manager. Paket evaluasi ini hanya memperbarui instalasi lokal dengan runtime dan skema database kompatibel. Backup lokal dibuat sebelum penggantian program. Jangan gunakan pada data produksi.
ButtonNext=&Lanjut >
ButtonInstall=&Perbarui
ButtonCancel=Batal
ButtonFinish=&Selesai
SetupAppTitle=Pembaruan
SetupWindowTitle=Pembaruan - %1
WizardPreparing=Menyiapkan Pembaruan
PreparingDesc=Sedang menyiapkan pembaruan [name].
WizardInstalling=Memperbarui Aplikasi
InstallingLabel=Mohon tunggu selama [name] diperbarui.
FinishedHeadingLabel=Pembaruan NusaRiksa Selesai
FinishedLabelNoIcons=NusaRiksa telah diperbarui.
FinishedLabel=NusaRiksa telah diperbarui.
ClickFinish=Klik Selesai untuk menutup program pembaruan.
[Files]
Source: "{#Payload}"; DestName: "upgrade-payload.zip"; Flags: dontcopy
Source: "update.ps1"; Flags: dontcopy
Source: "common.ps1"; Flags: dontcopy
Source: "server-firewall.ps1"; Flags: dontcopy
[Code]
#include "wizard-progress.iss"

function PerformUpdate(): String;
var ExitCode: Integer; PackageFile, Arguments: String;
begin
  Result := '';
  ExtractTemporaryFile('upgrade-payload.zip');
  ExtractTemporaryFile('update.ps1');
  ExtractTemporaryFile('common.ps1');
  ExtractTemporaryFile('server-firewall.ps1');
  PackageFile := ExpandConstant('{tmp}\upgrade-payload.zip');
  ShowWorkStage('Memverifikasi checksum paket pembaruan...');
  if Lowercase(GetSHA256OfFile(PackageFile)) <> Lowercase('{#PayloadSha256}') then begin
    Result := 'Checksum paket tidak sesuai.';
    exit;
  end;
  Arguments := '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' +
    ExpandConstant('{tmp}\update.ps1') + '" -Payload "' + PackageFile +
    '" -PayloadSha256 {#PayloadSha256}';
  ShowWorkStage('Memeriksa instalasi NusaRiksa yang sudah ada...');
  if not ExecAndLogOutput(ExpandConstant('{sys}\WindowsPowerShell\v1.0\powershell.exe'),
      Arguments, ExpandConstant('{tmp}'), SW_HIDE, ewWaitUntilTerminated, ExitCode, @OnWorkOutput) then begin
    Result := 'Pembaruan tidak dapat dijalankan.';
    exit;
  end;
  Log('NusaRiksa update exit code: ' + IntToStr(ExitCode));
  if ExitCode = 21 then
    Result := 'Transaksi sebelumnya telah dipulihkan. Jalankan kembali updater jika diperlukan.'
  else if ExitCode <> 0 then
    Result := 'Pembaruan tidak selesai. Jangan uninstall atau hapus data. Periksa layanan dan jalankan kembali updater jika pemulihan diperlukan.';
end;

function PrepareToInstall(var NeedsRestart: Boolean): String;
begin
  BeginWorkPage('Memperbarui NusaRiksa', 'Backup dan pembaruan aplikasi berlangsung secara bertahap.',
    'Menyiapkan paket pembaruan...');
  try
    Result := PerformUpdate();
  finally
    EndWorkPage();
  end;
end;
