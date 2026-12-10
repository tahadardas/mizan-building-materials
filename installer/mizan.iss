; Inno Setup script - Mizan (Building Materials Management)
#define AppName "ميزان - مركز المليحة لمواد البناء"
#define AppVersion "1.3.0"
#define SrcDir "..\build\windows\x64\runner\Release"

[Setup]
AppId={{6B1F2C4E-9A7D-4E53-8F0A-3D2E5A7C1B90}
AppName={#AppName}
AppVersion={#AppVersion}
AppPublisher=Mizan
DefaultDirName={code:DefaultInstallDir}
DefaultGroupName=Mizan
OutputDir=..\dist
OutputBaseFilename=Mizan-Setup-{#AppVersion}
Compression=lzma2
SolidCompression=yes
ArchitecturesInstallIn64BitMode=x64compatible
ArchitecturesAllowed=x64compatible
WizardStyle=modern
SetupIconFile=..\windows\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\mizan.exe
PrivilegesRequired=admin
; Database lives in <install folder>\Mizan and is never removed by uninstall.
UsePreviousAppDir=yes

[Languages]
Name: "arabic"; MessagesFile: "compiler:Languages\Arabic.isl"
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "إنشاء اختصار على سطح المكتب"; Flags: unchecked

[Dirs]
; Data folder named after the program, writable by normal users (not on Program Files).
Name: "{app}\Mizan"; Permissions: users-modify; Flags: uninsneveruninstall

[Files]
Source: "{#SrcDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{group}\ميزان"; Filename: "{app}\mizan.exe"
Name: "{autodesktop}\ميزان"; Filename: "{app}\mizan.exe"; Tasks: desktopicon

[Run]
Filename: "{app}\mizan.exe"; Description: "تشغيل ميزان"; Flags: nowait postinstall skipifsilent

[Code]
const
  DRIVE_FIXED = 3;

function GetDriveType(lpRootPathName: String): Cardinal;
  external 'GetDriveTypeW@kernel32.dll stdcall';

{ Install on the fixed drive (other than the Windows drive) with the most free
  space; fall back to the Windows drive when there is no other fixed drive. }
function DefaultInstallDir(Param: String): String;
var
  i: Integer;
  root, sysDrive, best: String;
  freeMB, totalMB, bestFree: Cardinal;
begin
  sysDrive := Uppercase(ExtractFileDrive(ExpandConstant('{sd}')));
  best := '';
  bestFree := 0;
  for i := 1 to 26 do
  begin
    root := Copy('ABCDEFGHIJKLMNOPQRSTUVWXYZ', i, 1) + ':';
    if (root <> sysDrive) and (GetDriveType(root + '') = DRIVE_FIXED) then
      if GetSpaceOnDisk(root + '', True, freeMB, totalMB) then
        if (best = '') or (freeMB > bestFree) then
        begin
          best := root;
          bestFree := freeMB;
        end;
  end;
  if best = '' then
    best := sysDrive;
  Result := best + '\Mizan';
end;
