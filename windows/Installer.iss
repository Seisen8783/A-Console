#ifndef AppVersion
#define AppVersion "0.1.6"
#endif
[Setup]
AppId=UnRealConsoleWindows
AppName=A Console
AppVersion={#AppVersion}
DefaultGroupName=A Console
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
OutputDir=dist
OutputBaseFilename=A-Console-{#AppVersion}-Windows-x64
Compression=lzma2/ultra64
SolidCompression=yes
UsePreviousTasks=no
WizardResizable=no
SetupIconFile=a-console.ico
UninstallDisplayIcon={app}\A Console.exe
AppPublisherURL=https://github.com/Seisen8783/A-Console
DefaultDirName={localappdata}\Programs\A Console

[Tasks]
Name: "appledevices"; Description: "Install bundled Apple Devices (offline)"; Check: InstallAppleDevicesInteractively

[Files]
Source: "dist\A Console\*"; DestDir: "{app}"; Flags: recursesubdirs ignoreversion
Source: "dist\bridge\*"; DestDir: "{app}\bridge"; Flags: recursesubdirs ignoreversion
Source: "dist\uv\*"; DestDir: "{app}\tools\uv"; Flags: ignoreversion; Check: NeedsBundledUV
Source: "dist\apple-devices\*"; DestDir: "{app}\apple-devices"; Flags: recursesubdirs ignoreversion
Source: "install-apple-devices.ps1"; DestDir: "{app}"; Flags: ignoreversion
Source: "..\LICENSE"; DestDir: "{app}"
Source: "..\macos\Tests\Fixtures\sample.gpx"; DestDir: "{app}\samples"
Source: "..\macos\Sources\UnRealConsole\Resources\default-track.kmz"; DestDir: "{app}\tracks"; Flags: ignoreversion

[Icons]
Name: "{group}\A Console"; Filename: "{app}\A Console.exe"

[Code]
var
  AppleDevicesProgress: TOutputMarqueeProgressWizardPage;

function NeedsBundledUV: Boolean;
begin
  Result := FileSearch('uv.exe', GetEnv('PATH')) = '';
end;

function InstallAppleDevicesInteractively: Boolean;
begin
  Result := not WizardSilent;
end;

function InstallAppleDevices: Boolean;
var
  PowerShell, Parameters: String;
  ResultCode: Integer;
begin
  PowerShell := ExpandConstant('{sys}\WindowsPowerShell\v1.0\powershell.exe');

  Parameters := '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File ' +
    AddQuotes(ExpandConstant('{app}\install-apple-devices.ps1'));
  AppleDevicesProgress.SetText('Installing Apple Devices from bundled files.', 'No download is required.');
  AppleDevicesProgress.Show;
  try
    AppleDevicesProgress.Animate;
    Result := ExecAsOriginalUser(PowerShell, Parameters,
      ExpandConstant('{sys}'), SW_HIDE, ewWaitUntilTerminated, ResultCode);
    if Result then
    begin
      Log('Apple Devices setup exit code: ' + IntToStr(ResultCode));
      Result := ResultCode = 0;
    end
    else
      Log('Could not start Apple Devices setup: ' + SysErrorMessage(ResultCode));
  finally
    AppleDevicesProgress.Hide;
  end;
end;

procedure CurStepChanged(CurStep: TSetupStep);
begin
  if (CurStep = ssPostInstall) and InstallAppleDevicesInteractively and
      WizardIsTaskSelected('appledevices') then
  begin
    while not InstallAppleDevices do
    begin
      if MsgBox('A Console is installed. Apple Devices could not be installed.' + #13#10 +
        'Check Windows app policies and %LOCALAPPDATA%\A Console\apple-devices-setup.log.' + #13#10 +
        'Choose Retry to try again or Cancel to finish without Apple Devices.',
        mbInformation, MB_RETRYCANCEL) <> IDRETRY then
        Break;
    end;
  end;
end;

procedure OpenRepository(Sender: TObject);
var
  ErrorCode: Integer;
begin
  if not ShellExec('open', 'https://github.com/Seisen8783/A-Console', '', '', SW_SHOWNORMAL, ewNoWait, ErrorCode) then
    MsgBox('Could not open GitHub Repository.', mbError, MB_OK);
end;

procedure InitializeWizard;
var
  Repository: TNewButton;
begin
  AppleDevicesProgress := CreateOutputMarqueeProgressPage('Apple Devices',
    'Preparing bundled iPhone USB support.');
  WizardForm.Caption := 'A Console {#AppVersion}';
  Repository := TNewButton.Create(WizardForm);
  Repository.Parent := WizardForm;
  Repository.Caption := 'GitHub Repository';
  Repository.SetBounds(ScaleX(12), WizardForm.CancelButton.Top, ScaleX(118), WizardForm.CancelButton.Height);
  Repository.OnClick := @OpenRepository;
end;
