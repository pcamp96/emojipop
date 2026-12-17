; EmojiPop installer. Per-user, no admin prompt.
; Build: scripts/release.sh (passes /DAppVersion and, when signing, /DSIGN with a signtool command).

#ifndef AppVersion
  #define AppVersion "0.0.0"
#endif

[Setup]
AppId={{6F0E3B52-7C1D-4B8E-9A43-2E5D7C9B1F60}
AppName=EmojiPop
AppVersion={#AppVersion}
AppVerName=EmojiPop {#AppVersion}
AppPublisher=Patrick Campanale
AppPublisherURL=https://emojipop.campanale.me
AppSupportURL=https://github.com/pcamp96/emojipop/issues
AppUpdatesURL=https://github.com/pcamp96/emojipop/releases
AppCopyright=Copyright (C) 2026 Patrick Campanale
VersionInfoVersion={#AppVersion}
VersionInfoDescription=EmojiPop Setup
DefaultDirName={localappdata}\Programs\EmojiPop
DisableDirPage=yes
DisableProgramGroupPage=yes
DisableReadyPage=yes
DisableWelcomePage=no
PrivilegesRequired=lowest
; One installer for both: native arm64 build on Windows on ARM, x64 everywhere else.
ArchitecturesAllowed=x64compatible or arm64
ArchitecturesInstallIn64BitMode=x64compatible or arm64
MinVersion=10.0.14393
OutputDir=..\dist
OutputBaseFilename=EmojiPop-Setup
SetupIconFile=..\assets\emojipop.ico
UninstallDisplayIcon={app}\EmojiPop.exe
UninstallDisplayName=EmojiPop
WizardStyle=modern
WizardImageFile=wizard-side.bmp
WizardSmallImageFile=wizard-small.bmp
Compression=lzma2/max
SolidCompression=yes
CloseApplications=no
#ifdef SIGN
SignTool=signtool
SignedUninstaller=yes
#endif

[Messages]
WizardSelectTasks=Startup
SelectTasksDesc=Should EmojiPop start when you sign in?
SelectTasksLabel2=EmojiPop runs quietly in the notification area by the clock. You can change this any time in its Settings.
WelcomeLabel2=This installs EmojiPop {#AppVersion}.%n%nAfter setup, type a colon and a few letters in any app, like :fire, then press Enter.
FinishedLabel=EmojiPop is installed and lives in the notification area by the clock. Click its icon any time for settings.

[Tasks]
Name: startup; Description: "Start EmojiPop when I sign in to Windows"

[Files]
Source: "..\dist\EmojiPop.exe"; DestDir: "{app}"; Check: not IsArm64; Flags: ignoreversion
Source: "..\dist\EmojiPop-arm64.exe"; DestDir: "{app}"; DestName: "EmojiPop.exe"; Check: IsArm64; Flags: ignoreversion
; Same file again, only for PrepareToInstall to run its --quit.
Source: "..\dist\EmojiPop-arm64.exe"; Flags: dontcopy

[Icons]
Name: "{autoprograms}\EmojiPop"; Filename: "{app}\EmojiPop.exe"; Comment: "Type :name to insert an emoji anywhere"

[Registry]
Root: HKCU; Subkey: "Software\Microsoft\Windows\CurrentVersion\Run"; ValueType: string; ValueName: "EmojiPop"; ValueData: """{app}\EmojiPop.exe"" --background"; Tasks: startup; Flags: uninsdeletevalue

[Run]
Filename: "{app}\EmojiPop.exe"; Parameters: "--background"; Description: "Start EmojiPop now"; Flags: nowait postinstall

[UninstallRun]
Filename: "{app}\EmojiPop.exe"; Parameters: "--quit"; Flags: runhidden waituntilterminated; RunOnceId: "QuitEmojiPop"

[UninstallDelete]
Type: filesandordirs; Name: "{userappdata}\EmojiPop"
Type: dirifempty; Name: "{app}"

[Code]
const
  RunKey = 'Software\Microsoft\Windows\CurrentVersion\Run';

function PrepareToInstall(var NeedsRestart: Boolean): String;
var
  ResultCode: Integer;
  Exe: String;
begin
  Result := '';
  { Close a running copy so its exe can be replaced. Use the new exe's --quit:
    an older installed copy may not understand it and would start instead. }
  if IsArm64 then Exe := 'EmojiPop-arm64.exe' else Exe := 'EmojiPop.exe';
  ExtractTemporaryFile(Exe);
  Exe := ExpandConstant('{tmp}\') + Exe;
  Exec(Exe, '--quit', '', SW_HIDE, ewWaitUntilTerminated, ResultCode);
  { Last resort if it didn't close within --quit's 5 seconds. }
  Exec(ExpandConstant('{sys}\taskkill.exe'), '/F /IM EmojiPop.exe', '', SW_HIDE, ewWaitUntilTerminated, ResultCode);
end;

procedure CurStepChanged(CurStep: TSetupStep);
begin
  { Unticking the startup box also clears an entry from an earlier install or from Settings. }
  if (CurStep = ssPostInstall) and not WizardIsTaskSelected('startup') then
    RegDeleteValue(HKEY_CURRENT_USER, RunKey, 'EmojiPop');
end;

procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
begin
  { Settings can turn startup on after install; remove it either way. }
  if CurUninstallStep = usUninstall then
    RegDeleteValue(HKEY_CURRENT_USER, RunKey, 'EmojiPop');
end;
