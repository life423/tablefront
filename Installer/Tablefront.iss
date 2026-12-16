; Compile with BuildInstaller.ps1. The Unity player needs every runtime folder.
#ifndef BuildDirectory
  #error BuildDirectory must point to the complete Windows player build.
#endif
#ifndef OutputDirectory
  #error OutputDirectory must be supplied.
#endif
#ifndef AppVersion
  #define AppVersion "0.7.0"
#endif

[Setup]
AppId={{6EBC15BC-6E51-4390-B9A5-8A20F5A904BA}
AppName=Tablefront
AppVersion={#AppVersion}
AppVerName=Tablefront {#AppVersion}
AppPublisher=Lumen Workshop
AppPublisherURL=https://github.com/life423/tablefront
AppSupportURL=https://github.com/life423/tablefront/issues
AppUpdatesURL=https://github.com/life423/tablefront/releases/latest
DefaultDirName={localappdata}\Programs\Tablefront
DefaultGroupName=Tablefront
; One confirmation before installing. Keep the task IDs for unattended QA.
DisableStartupPrompt=yes
DisableWelcomePage=yes
DisableDirPage=yes
DisableProgramGroupPage=yes
DisableReadyPage=no
DisableReadyMemo=yes
UsePreviousTasks=no
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0
OutputDir={#OutputDirectory}
OutputBaseFilename=Tablefront-Setup-v{#AppVersion}
SetupIconFile=..\Assets\Branding\Tablefront.ico
UninstallDisplayIcon={app}\StartTablefront.exe
WizardStyle=modern dynamic
Compression=lzma2/max
SolidCompression=yes
CloseApplications=no
RestartApplications=no
UninstallDisplayName=Tablefront
VersionInfoVersion={#AppVersion}.0

[Messages]
WizardReady=Install Tablefront
ReadyLabel1=Install Tablefront for your Windows account, with desktop and Start menu shortcuts.
ReadyLabel2b=Click Install to begin. If Tablefront is running, close it first.
FinishedHeadingLabel=Tablefront is ready
FinishedLabel=Tablefront is installed. You can also open it from your desktop or Start menu.
FinishedLabelNoIcons=Tablefront is installed.
ClickFinish=Click Play to start the game, or Close to finish setup.

[Tasks]
Name: "desktopicon"; Description: "Create a &desktop icon"; GroupDescription: "Shortcuts:"
Name: "startmenuicon"; Description: "Create a &Start menu shortcut"; GroupDescription: "Shortcuts:"

[Files]
Source: "{#BuildDirectory}\StartTablefront.exe"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#BuildDirectory}\Tablefront.exe"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#BuildDirectory}\UnityPlayer.dll"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#BuildDirectory}\UnityCrashHandler64.exe"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#BuildDirectory}\dstorage.dll"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#BuildDirectory}\dstoragecore.dll"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#BuildDirectory}\D3D12\*"; DestDir: "{app}\D3D12"; Excludes: "*.pdb,*.mdb"; Flags: ignoreversion recursesubdirs createallsubdirs
Source: "{#BuildDirectory}\MonoBleedingEdge\*"; DestDir: "{app}\MonoBleedingEdge"; Excludes: "*.pdb,*.mdb"; Flags: ignoreversion recursesubdirs createallsubdirs
Source: "{#BuildDirectory}\Tablefront_Data\*"; DestDir: "{app}\Tablefront_Data"; Excludes: "*.pdb,*.mdb"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
; Always use the startup-fix launcher, including the finish-page launch below.
Name: "{userdesktop}\Tablefront"; Filename: "{app}\StartTablefront.exe"; WorkingDir: "{app}"; AppUserModelID: "LumenWorkshop.Tablefront"; Tasks: desktopicon
Name: "{group}\Tablefront"; Filename: "{app}\StartTablefront.exe"; WorkingDir: "{app}"; AppUserModelID: "LumenWorkshop.Tablefront"; Tasks: startmenuicon

[Code]
var
  CloseButton: TNewButton;
  CloseWithoutPlay: Boolean;

procedure CloseSetup(Sender: TObject);
begin
  CloseWithoutPlay := True;
  { Use Inno's normal successful finish path without launching the game. }
  WizardForm.NextButton.OnClick(WizardForm.NextButton);
end;

procedure InitializeWizard;
begin
  CloseButton := TNewButton.Create(WizardForm);
  CloseButton.Parent := WizardForm;
  CloseButton.SetBounds(WizardForm.CancelButton.Left, WizardForm.CancelButton.Top,
    WizardForm.CancelButton.Width, WizardForm.CancelButton.Height);
  CloseButton.Anchors := WizardForm.CancelButton.Anchors;
  CloseButton.Caption := '&Close';
  CloseButton.Cancel := True;
  CloseButton.OnClick := @CloseSetup;
  CloseButton.Visible := False;
end;

function ShouldSkipPage(PageID: Integer): Boolean;
begin
  { Shortcuts are automatic; /MERGETASKS can still suppress them during QA. }
  Result := PageID = wpSelectTasks;
end;

procedure CurPageChanged(CurPageID: Integer);
begin
  CloseButton.Visible := CurPageID = wpFinished;
  if CurPageID = wpReady then
    Log('Tablefront: Install is the only pre-installation page.')
  else if CurPageID = wpFinished then
  begin
    WizardForm.NextButton.Caption := '&Play';
    Log('Tablefront: installation complete; Play or Close is available.');
  end;
end;

function NextButtonClick(CurPageID: Integer): Boolean;
var
  ResultCode: Integer;
begin
  Result := True;
  { Silent setup must never open the game, including unattended upgrades. }
  if (CurPageID <> wpFinished) or WizardSilent or CloseWithoutPlay then
    Exit;

  if not Exec(ExpandConstant('{app}\StartTablefront.exe'), '',
    ExpandConstant('{app}'), SW_SHOWNORMAL, ewNoWait, ResultCode) then
  begin
    MsgBox('Tablefront is installed, but could not start.' + #13#10 +
      SysErrorMessage(ResultCode) + #13#10 + #13#10 +
      'Try the Tablefront shortcut on your desktop or in the Start menu.',
      mbError, MB_OK);
    Result := False;
  end;
end;
