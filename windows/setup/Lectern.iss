; Lectern's installer, for Inno Setup 7. build.py calls it and gives AppVersion, RuntimeVersion and Payload.
;
; Programs go to %LOCALAPPDATA%\Programs\Lectern, Python and ffmpeg to %LOCALAPPDATA%\Lectern\runtime, beside the models
; and settings the app keeps there. No admin rights, nothing outside the user's own folders.
;
; Two rules decide the code below. A recording is never lost: Setup asks Lectern to save and end, and changes nothing
; when it doesn't. And nothing is ever half replaced: the new app and the new runtime are unpacked beside the old ones, and
; take their places by renaming when everything is there. Until then the old Lectern works.

#ifndef Fast
  #define Pack "lzma2/ultra64"
#else
  #define Pack "zip/1"
#endif

; How much room the parts take, from build.py.
#include AddBackslash(Payload) + "sizes.iss"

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
; The uninstaller removes both folders by itself: they have other names by then.
Source: "{#Payload}\app\*"; DestDir: "{app}.new"; Flags: recursesubdirs ignoreversion uninsneveruninstall
Source: "{#Payload}\engine\*"; DestDir: "{app}.new\engine"; Flags: recursesubdirs ignoreversion uninsneveruninstall
Source: "{#Payload}\licences\*"; DestDir: "{app}.new\licences"; Flags: recursesubdirs ignoreversion uninsneveruninstall
Source: "{#Payload}\runtime\*"; DestDir: "{localappdata}\Lectern\runtime.new"; Flags: recursesubdirs ignoreversion uninsneveruninstall; Check: NewRuntime

[Icons]
; The id is the one Lectern shows notifications under.
Name: "{autoprograms}\Lectern"; Filename: "{app}\Lectern.exe"; AppUserModelID: "Lectern"

[Run]
Filename: "{app}\Lectern.exe"; Description: "Open Lectern"; Flags: nowait postinstall skipifsilent

[Code]
var
  Paused: TStringList;       // the scheduled tasks that Setup turned off, to turn on again
  RuntimeIsNew: Boolean;
  SwapFailed: Boolean;
  Before: String;            // the version that is replaced, or empty

const
  Uninstaller = 'Software\Microsoft\Windows\CurrentVersion\Uninstall\{7B0E4C52-6E0C-4B7B-9B53-3C1E0B7A9D11}_is1';
  RunOnce = 'Software\Microsoft\Windows\CurrentVersion\RunOnce';

function Support: String;
begin
  Result := ExpandConstant('{localappdata}\Lectern');
end;

function App: String;
begin
  Result := ExpandConstant('{localappdata}\Programs\Lectern');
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
    // Only what can be Lectern's: to go through every program of the PC one by one takes more than a second.
    Found := Windows.ExecQuery('SELECT ExecutablePath FROM Win32_Process WHERE ExecutablePath LIKE "%\\Lectern\\%"');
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
  Exe := App + '\Lectern.exe';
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
  while (Code = 0) and (Running > 0) and (Tries < 60) do begin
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

// ---- Taking the places of the old ones
//
// The order: runtime to runtime.old, runtime.new to runtime, Lectern to Lectern.old, Lectern.new to Lectern. With the last one
// the update is done. If Setup or the PC dies before that, all of it is taken back, by the next Setup or by Windows at the
// next sign-in, whichever is first. Setup leaves a small script for that, which is also the sign that there is something to do.

function Repair: String;
begin
  Result := Support + '\setup-repair.cmd';
end;

procedure ForgetRepair;
begin
  DeleteFile(Repair);
  RegDeleteValue(HKCU, RunOnce, 'LecternSetup');
end;

function LeaveRepair: Boolean;
begin
  // Paths by variable: a user's name can have letters that a script can't.
  Result := SaveStringToFile(Repair,
    '@echo off' + #13#10
    + 'cd /d "%LOCALAPPDATA%" || exit /b 1' + #13#10
    + 'if not exist Programs\Lectern if exist Programs\Lectern.old\Lectern.exe ren Programs\Lectern.old Lectern' + #13#10
    + 'if exist Programs\Lectern.old goto done' + #13#10
    + 'if exist Lectern\runtime.old if exist Lectern\runtime ren Lectern\runtime runtime.new' + #13#10
    + 'if exist Lectern\runtime.old if not exist Lectern\runtime ren Lectern\runtime.old runtime' + #13#10
    + ':done' + #13#10
    + '(goto) 2>nul & del "%~f0"' + #13#10, False)   // ends the script first, which would else miss its own next line
    and RegWriteStringValue(HKCU, RunOnce, 'LecternSetup', 'cmd.exe /d /c "%LOCALAPPDATA%\Lectern\setup-repair.cmd"');
end;

// The same as the script. True when nothing is left to take back.
function TakeBack: Boolean;
begin
  Result := True;
  if FileExists(Repair) then begin
    if not DirExists(App) and FileExists(App + '.old\Lectern.exe') then
      Result := RenameFile(App + '.old', App);
    if Result and not DirExists(App + '.old') and DirExists(Support + '\runtime.old') then begin
      if DirExists(Support + '\runtime') and RemoveFolder(Support + '\runtime.new') then
        RenameFile(Support + '\runtime', Support + '\runtime.new');
      Result := RenameFile(Support + '\runtime.old', Support + '\runtime');
    end;
    if Result then
      ForgetRepair;
  end else if not DirExists(Support + '\runtime') and DirExists(Support + '\runtime.old') then
    Result := RenameFile(Support + '\runtime.old', Support + '\runtime');
end;

procedure ExitProcess(Code: Cardinal); external 'ExitProcess@kernel32.dll stdcall';

// For test_install.py: /breakoff=runtime or =app ends Setup between two renames, as a power cut would.
procedure BreakOff(const After: String);
begin
  if ExpandConstant('{param:breakoff|no}') = After then
    ExitProcess(99);
end;

function Replace(const Folder: String): Boolean;
var
  Tries: Integer;
begin
  Result := False;
  for Tries := 1 to 20 do begin
    if not DirExists(Folder) or RenameFile(Folder, Folder + '.old') then begin
      if Folder = App then
        BreakOff('app');
      Result := RenameFile(Folder + '.new', Folder);
      if Result then
        Exit;
      RenameFile(Folder + '.old', Folder);
    end;
    Sleep(500);  // a virus scanner reads new files, and holds the folder meanwhile
  end;
end;

// The uninstaller and its list are in the app's folder, and Setup has just written them there.
function BringUninstaller: Boolean;
var
  Found: TFindRec;
begin
  Result := FindFirst(App + '\unins*', Found);
  if Result then begin
    repeat
      Result := CopyFile(App + '\' + Found.Name, App + '.new\' + Found.Name, False);
    until not Result or not FindNext(Found);
    FindClose(Found);
  end;
end;

// False: nothing was replaced.
function Swap: Boolean;
begin
  // Setup has listed the new version already. Until it is in its place, and if it never gets there, it is the old one.
  if Before <> '' then
    RegWriteStringValue(HKCU, Uninstaller, 'DisplayVersion', Before);
  // Someone can have opened Lectern while Setup was unpacking.
  Result := (CloseLectern = '') and BringUninstaller and LeaveRepair;
  if not Result then begin
    if Running > 0 then
      Postpone;
    ForgetRepair;
    Exit;
  end;
  if RuntimeIsNew then
    Result := Replace(Support + '\runtime');
  if Result then begin
    BreakOff('runtime');
    Result := Replace(App);
  end;
  if not Result then begin
    if Running > 0 then
      Postpone;
    TakeBack;
    Exit;
  end;
  RegWriteStringValue(HKCU, Uninstaller, 'DisplayVersion', '{#AppVersion}');
  ForgetRepair;
  RemoveFolder(Support + '\runtime.old');
  RemoveFolder(App + '.old');
end;

// ---- Setup

procedure ChooseRuntime;
begin
  // An update leaves a runtime that is right alone, which saves a minute. Installing the same version again repairs it.
  RuntimeIsNew := (RuntimeVersion <> '{#RuntimeVersion}') or (Before = '{#AppVersion}');
end;

function InitializeSetup: Boolean;
begin
  Paused := TStringList.Create;
  TakeBack;
  Before := '';
  RegQueryStringValue(HKCU, Uninstaller, 'DisplayVersion', Before);
  ChooseRuntime;
  Result := True;
end;

// Empty when the new files fit beside the old ones.
function Room: String;
var
  Free, Total: Int64;
  Needed: Integer;
begin
  Result := '';
  Needed := {#AppMB} + 100;
  if RuntimeIsNew then
    Needed := Needed + {#RuntimeMB};
  if GetSpaceOnDisk64(ExpandConstant('{localappdata}'), Free, Total) and (Free div 1048576 < Needed) then
    Result := 'This disk has too little room for Lectern, so nothing was changed. Make ' + IntToStr(Needed) + ' MB free, and start this again.';
end;

function PrepareToInstall(var NeedsRestart: Boolean): String;
begin
  Result := Room;
  if Result <> '' then
    Exit;
  EachTask('pause');
  Result := CloseLectern;
  // What could not be taken back at the start, because it was in use.
  if (Result = '') and not (TakeBack and RemoveFolder(Support + '\runtime.new') and RemoveFolder(App + '.new')
     and RemoveFolder(Support + '\runtime.old') and RemoveFolder(App + '.old')) then
    Result := 'Setup could not clear away what an earlier one left behind. Restart the PC and start this again.';
  if Result = '' then
    ChooseRuntime
  else
    EachTask('resume');
end;

procedure CurStepChanged(CurStep: TSetupStep);
begin
  if (CurStep = ssPostInstall) and not Swap then begin
    SwapFailed := True;
    RemoveFolder(Support + '\runtime.new');
    RemoveFolder(App + '.new');
    SuppressibleMsgBox('Setup could not replace Lectern, because Lectern or another program is using its files. Nothing was changed. '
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
  Exe := App + '\Lectern.exe';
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

// All of the app but the uninstaller, which removes itself at the end.
procedure RemoveApp;
var
  Found: TFindRec;
  Names: TStringList;
  I: Integer;
begin
  RemoveFolder(App + '.new');
  RemoveFolder(App + '.old');
  ForgetRepair;
  // First the names, then the removing: a folder that changes while it is listed can leave some out.
  Names := TStringList.Create;
  if FindFirst(App + '\*', Found) then begin
    repeat
      if (Found.Name <> '.') and (Found.Name <> '..') and (Pos('unins', Lowercase(Found.Name)) <> 1) then
        Names.Add(Found.Name);
    until not FindNext(Found);
    FindClose(Found);
  end;
  for I := 0 to Names.Count - 1 do
    if not DelTree(App + '\' + Names[I], DirExists(App + '\' + Names[I]), True, True) then
      Log('Could not remove all of ' + Names[I]);
  Names.Free;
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
  if CurUninstallStep = usUninstall then
    RemoveApp;
  if CurUninstallStep = usPostUninstall then begin
    // Programs. The rest of the folder is the user's: only what is named here goes, and only after a yes. A recording
    // that was never saved is in the folder Recording, and that stays whatever the answer is.
    Forget('runtime'); Forget('runtime.new'); Forget('runtime.old');
    Forget('venv'); Forget('venv.new'); Forget('venv.old');
    Forget('Updates'); Forget('update-postponed');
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
