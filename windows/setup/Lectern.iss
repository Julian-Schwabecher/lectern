; Lectern's installer, for Inno Setup 7. build.py calls it and gives AppVersion, RuntimeVersion and Payload.
;
; Programs go to %LOCALAPPDATA%\Programs\Lectern, Python and ffmpeg to %LOCALAPPDATA%\Lectern\runtime, beside the models
; and settings the app keeps there. No admin rights, nothing outside the user's own folders.
;
; Two rules decide the code below. A recording is never lost: Setup asks Lectern to save and end, and changes nothing
; when it doesn't. And the runtime is never half replaced: the new one is unpacked beside the old one and renamed.

#ifndef Fast
  #define Pack "lzma2/normal"
#else
  #define Pack "zip/1"
#endif

[Setup]
AppId={{7B0E4C52-6E0C-4B7B-9B53-3C1E0B7A9D11}
AppName=Lectern
AppVersion={#AppVersion}
AppVerName=Lectern {#AppVersion}
AppPublisher=Julian Schwabecher
AppPublisherURL=https://github.com/Julian-Schwabecher/lectern
AppSupportURL=https://github.com/Julian-Schwabecher/lectern/issues
VersionInfoVersion={#AppVersion}
SetupArchitecture=x64
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0.19041
PrivilegesRequired=lowest
DefaultDirName={localappdata}\Programs\Lectern
UsePreviousAppDir=no
DisableDirPage=yes
DisableProgramGroupPage=yes
DisableReadyPage=yes
; Lectern is closed by the code below. Windows' own way would end it in the middle of a recording.
CloseApplications=no
RestartApplications=no
SetupMutex=Lectern-Setup
SetupIconFile={#Payload}\Lectern.ico
UninstallDisplayIcon={app}\Lectern.exe
UninstallDisplayName=Lectern
OutputBaseFilename=Lectern-Setup-{#AppVersion}
Compression={#Pack}
SolidCompression=yes
; Four blocks at a time: minutes faster, a few MB larger.
LZMANumBlockThreads=4
LZMAUseSeparateProcess=yes
WizardStyle=modern

[Files]
Source: "{#Payload}\app\*"; DestDir: "{app}"; Flags: recursesubdirs ignoreversion
Source: "{#Payload}\engine\*"; DestDir: "{app}\engine"; Flags: recursesubdirs ignoreversion
Source: "{#Payload}\licences\*"; DestDir: "{app}\licences"; Flags: recursesubdirs ignoreversion
Source: "{#Payload}\runtime\*"; DestDir: "{localappdata}\Lectern\runtime.new"; Flags: recursesubdirs ignoreversion uninsneveruninstall; Check: NewRuntime

[InstallDelete]
; What an older version had and this one doesn't.
Type: files; Name: "{app}\*.dll"
Type: filesandordirs; Name: "{app}\engine"

[Icons]
; The id is the one Lectern shows notifications under.
Name: "{autoprograms}\Lectern"; Filename: "{app}\Lectern.exe"; AppUserModelID: "Lectern"

[Run]
Filename: "{app}\Lectern.exe"; Description: "Open Lectern"; Flags: nowait postinstall skipifsilent

[UninstallDelete]
Type: filesandordirs; Name: "{app}\engine"

[Code]
var
  Paused: TStringList;       // the scheduled tasks that Setup turned off, to turn on again
  RuntimeIsNew: Boolean;
  SwapFailed: Boolean;

function Support: String;
begin
  Result := ExpandConstant('{localappdata}\Lectern');
end;

function RemoveFolder(const Path: String): Boolean;
begin
  Result := not DirExists(Path) or DelTree(Path, True, True, True);
end;

// An update that Lectern started itself: /startagain=window or =background. Nobody is there to answer a question.
function ByItself: Boolean;
begin
  Result := ExpandConstant('{param:startagain|no}') <> 'no';
end;

// Lectern was opened again before Setup could close it, and is in use. It finds this and offers the update another time.
procedure Postpone;
begin
  if ByItself then
    SaveStringToFile(Support + '\update-postponed', '{#AppVersion}', False);
end;

// ---- Scheduled tasks

procedure EachTask(const What: String);
var
  Service, Folder, Tasks, Task: Variant;
  I: Integer;
begin
  try
    Service := CreateOleObject('Schedule.Service');
    Service.Connect;
    Folder := Service.GetFolder('\Lectern');
    Tasks := Folder.GetTasks(1);
    for I := Tasks.Count downto 1 do begin
      Task := Tasks.Item[I];
      if What = 'delete' then
        Folder.DeleteTask(Task.Name, 0)
      else if What = 'pause' then begin
        if Task.Enabled then begin
          Task.Enabled := False;
          Paused.Add(Task.Name);
        end;
      end else if Paused.IndexOf(Task.Name) >= 0 then
        Task.Enabled := True;
    end;
    if What = 'delete' then
      Service.GetFolder('\').DeleteFolder('Lectern', 0);
  except
    // No such folder is the usual reason: Lectern makes its tasks when it is set up.
    Log('Tasks, ' + What + ': ' + GetExceptionMessage);
  end;
end;

// ---- Closing Lectern

// How many programs run from the folders Setup is about to change. -1: Windows doesn't say.
function Running: Integer;
var
  Locator, Windows, Found, One: Variant;
  I: Integer;
  Path: String;
begin
  Result := -1;
  try
    Locator := CreateOleObject('WbemScripting.SWbemLocator');
    Windows := Locator.ConnectServer('.', 'root\CIMV2');
    Found := Windows.ExecQuery('SELECT ExecutablePath FROM Win32_Process WHERE ExecutablePath IS NOT NULL');
    Result := 0;
    for I := 0 to Found.Count - 1 do begin
      One := Found.ItemIndex(I);
      Path := Lowercase(One.ExecutablePath);
      // The uninstaller itself is in the app's folder too.
      if ((Pos(Lowercase(ExpandConstant('{localappdata}\Programs\Lectern\')), Path) = 1) and (Pos('\unins', Path) = 0))
         or (Pos(Lowercase(Support + '\runtime\'), Path) = 1) or (Pos(Lowercase(Support + '\venv\'), Path) = 1) then begin
        Log('Still running: ' + Path);
        Result := Result + 1;
      end;
    end;
  except
    Log('Processes: ' + GetExceptionMessage);
    Result := -1;
  end;
end;

// Empty when nothing of Lectern runs any more, otherwise what to tell the user. Nothing is ever killed.
function CloseLectern: String;
var
  Exe: String;
  Code, Tries: Integer;
begin
  Result := '';
  if Running = 0 then
    Exit;
  Exe := ExpandConstant('{localappdata}\Programs\Lectern\Lectern.exe');
  Code := 0;
  if FileExists(Exe) then begin
    if not Exec(Exe, '--quit', '', SW_SHOWNORMAL, ewWaitUntilTerminated, Code) then
      Code := 1;
    if (Code = 3) or (Code = 4) then
      Postpone;
    if Code = 3 then begin
      // The question's answer without anyone there is yes, which is right for an update somebody started, and only for that.
      if ByItself then begin
        Result := 'Lectern is recording again, so nothing was changed.';
        Exit;
      end;
      if SuppressibleMsgBox('Lectern is recording. Stop the recording, save it and go on?', mbConfirmation,
           MB_YESNO or MB_DEFBUTTON2, IDYES) <> IDYES then begin
        Result := 'Lectern is still recording, and nothing was changed. Start this again after the lecture.';
        Exit;
      end;
      if not Exec(Exe, '--quit --save', '', SW_SHOWNORMAL, ewWaitUntilTerminated, Code) then
        Code := 1;
    end;
    Log('Lectern --quit: ' + IntToStr(Code));
  end;
  // Windows lists a program for a moment after it has ended.
  Tries := 0;
  while (Code = 0) and (Running > 0) and (Tries < 20) do begin
    Sleep(500);
    Tries := Tries + 1;
  end;
  if Code = 4 then
    Result := 'Something you typed in Lectern is not saved yet, so nothing was changed. Save or discard it, and start this again.'
  else if (Code <> 0) or (Running > 0) then
    Result := 'Lectern is still working and did not close, so nothing was changed. '
      + 'Quit Lectern from its icon in the taskbar corner, wait a minute, and start this again.';
end;

// ---- The runtime

function RuntimeVersion: String;
var
  Text: AnsiString;
begin
  Result := '';
  if LoadStringFromFile(Support + '\runtime\version.txt', Text) then
    Result := Trim(String(Text));
end;

function NewRuntime: Boolean;
begin
  Result := RuntimeIsNew;
end;

// Two renames. A PC that loses power between them has the old one as runtime.old, and the next Setup puts it back.
function SwapRuntime: Boolean;
var
  Tries: Integer;
begin
  Result := False;
  for Tries := 1 to 20 do begin
    if not DirExists(Support + '\runtime') or RenameFile(Support + '\runtime', Support + '\runtime.old') then begin
      Result := RenameFile(Support + '\runtime.new', Support + '\runtime');
      if Result then
        Break;
      RenameFile(Support + '\runtime.old', Support + '\runtime');
    end;
    Sleep(500);  // a virus scanner reads new files, and holds the folder meanwhile
  end;
  if Result then
    RemoveFolder(Support + '\runtime.old');
end;

// ---- Setup

function InitializeSetup: Boolean;
var
  Before: String;
begin
  Paused := TStringList.Create;
  if not DirExists(Support + '\runtime') and DirExists(Support + '\runtime.old') then
    RenameFile(Support + '\runtime.old', Support + '\runtime');
  // An update leaves a runtime that is right alone, which saves a minute. Installing the same version again repairs it.
  Before := '';
  RegQueryStringValue(HKCU, 'Software\Microsoft\Windows\CurrentVersion\Uninstall\{7B0E4C52-6E0C-4B7B-9B53-3C1E0B7A9D11}_is1',
    'DisplayVersion', Before);
  RuntimeIsNew := (RuntimeVersion <> '{#RuntimeVersion}') or (Before = '{#AppVersion}');
  Result := True;
end;

function PrepareToInstall(var NeedsRestart: Boolean): String;
begin
  EachTask('pause');
  Result := CloseLectern;
  if (Result = '') and not RemoveFolder(Support + '\runtime.new') then
    Result := 'Setup could not remove ' + Support + '\runtime.new. Restart the PC and start this again.';
  if Result = '' then
    RemoveFolder(Support + '\runtime.old')
  else
    EachTask('resume');
end;

procedure CurStepChanged(CurStep: TSetupStep);
begin
  if (CurStep = ssPostInstall) and RuntimeIsNew and not SwapRuntime then begin
    SwapFailed := True;
    SuppressibleMsgBox('Setup could not replace Lectern''s Python and ffmpeg, because another program is using them. '
      + 'Restart the PC and start Setup again. Your recordings are safe.', mbError, MB_OK, IDOK);
  end;
end;

function GetCustomSetupExitCode: Integer;
begin
  Result := 0;
  if SwapFailed then
    Result := 20;
end;

// An update that Lectern started itself ends with /startagain=window or =background. Lectern has ended for it, so it comes back
// whether the update worked or not. It is no line of [Run], because that is left out when Setup gives up.
procedure StartAgain;
var
  How, Exe: String;
  Code: Integer;
begin
  How := ExpandConstant('{param:startagain|no}');
  Exe := ExpandConstant('{localappdata}\Programs\Lectern\Lectern.exe');
  if ((How <> 'window') and (How <> 'background')) or not FileExists(Exe) then
    Exit;
  // It is open already, and its window must not come up in the middle of a lecture.
  if Running > 0 then
    Exit;
  if How = 'background' then
    How := '--background'
  else
    How := '';
  if not Exec(Exe, How, '', SW_SHOWNORMAL, ewNoWait, Code) then
    Log('Lectern did not start again: ' + SysErrorMessage(Code));
end;

procedure DeinitializeSetup;
begin
  if (Paused <> nil) and (Paused.Count > 0) then
    EachTask('resume');
  StartAgain;
end;

// ---- Uninstall

function FolderSize(const Path: String): Int64;
var
  Found: TFindRec;
begin
  Result := 0;
  if FindFirst(Path + '\*', Found) then
    try
      repeat
        if (Found.Name <> '.') and (Found.Name <> '..') then
          if (Found.Attributes and FILE_ATTRIBUTE_DIRECTORY) = 0 then
            Result := Result + Int64(Found.SizeHigh) * 4294967296 + Found.SizeLow
          else if (Found.Attributes and FILE_ATTRIBUTE_REPARSE_POINT) = 0 then
            Result := Result + FolderSize(Path + '\' + Found.Name);
      until not FindNext(Found);
    finally
      FindClose(Found);
    end;
end;

// A folder with lectures in it stays, whatever its name is: the Meetings folder can be anywhere.
function HasLectures(const Path: String): Boolean;
begin
  Result := DirExists(Path + '\Inbox') or DirExists(Path + '\Transcripts') or DirExists(Path + '\Processed');
end;

procedure Forget(const Name: String);
var
  Path: String;
begin
  Path := Support + '\' + Name;
  if DirExists(Path) then begin
    if HasLectures(Path) then
      Log('Kept, it has lectures in it: ' + Path)
    else if not RemoveFolder(Path) then
      Log('Could not remove all of ' + Path);
  end else
    DeleteFile(Path);
end;

// For a test or a script: yes to both questions below, which nobody is there to answer: unins000.exe /SILENT /everything=yes.
function Unasked: Integer;
begin
  Result := IDNO;
  if ExpandConstant('{param:everything|no}') = 'yes' then
    Result := IDYES;
end;

// The app keeps its choices, timetable and such as .json files right in the folder.
function HasSettings: Boolean;
var
  Found: TFindRec;
begin
  Result := FindFirst(Support + '\*.json', Found);
  if Result then
    FindClose(Found);
end;

function HasFiles(const Folder: String): Boolean;
var
  Found: TFindRec;
begin
  Result := False;
  if FindFirst(Folder + '\*', Found) then begin
    repeat
      if (Found.Name <> '.') and (Found.Name <> '..') then
        Result := True;
    until Result or not FindNext(Found);
    FindClose(Found);
  end;
end;

procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
var
  Problem: String;
  Size: Int64;
begin
  if CurUninstallStep = usAppMutexCheck then begin
    Paused := TStringList.Create;
    EachTask('pause');
    Problem := CloseLectern;
    if Problem <> '' then begin
      EachTask('resume');
      SuppressibleMsgBox(Problem, mbError, MB_OK, IDOK);
      Abort;
    end;
    EachTask('delete');
    RegDeleteValue(HKCU, 'Software\Microsoft\Windows\CurrentVersion\Run', 'Lectern');
    RegDeleteKeyIncludingSubkeys(HKCU, 'Software\Classes\AppUserModelId\Lectern');  // its notifications
  end;
  if CurUninstallStep = usPostUninstall then begin
    // Programs. The rest of the folder is the user's: only what is named here goes, and only after a yes. A recording
    // that was never saved is in the folder Recording, and that stays whatever the answer is.
    Forget('runtime'); Forget('runtime.new'); Forget('runtime.old');
    Forget('venv'); Forget('venv.new'); Forget('venv.old');
    Forget('Updates');
    // A save that was cut off is finished by the next Lectern, from what is noted here. Without it a lecture stays half moved.
    if not HasFiles(Support + '\Caches\meeting-transcriber-saves') then
      Forget('Caches');
    if DirExists(Support + '\Models') then begin
      Size := FolderSize(Support + '\Models') div 1000000;
      if SuppressibleMsgBox('Remove the speech models too (' + IntToStr(Size) + ' MB)? Lectern would download them again.',
           mbConfirmation, MB_YESNO, Unasked) = IDYES then
        Forget('Models');
    end;
    if HasSettings then
      if SuppressibleMsgBox('Remove Lectern''s settings and timetable too? Your recordings, transcripts and word lists stay in any case.',
           mbConfirmation, MB_YESNO or MB_DEFBUTTON2, Unasked) = IDYES then begin
        DelTree(Support + '\*.json', False, True, False);
        Forget('agents'); Forget('Logs'); Forget('Lectern.ico');
      end;
    RemoveDir(Support);  // only if it is empty
  end;
end;
