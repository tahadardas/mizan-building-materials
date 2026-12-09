; Inno Setup script - Mizan (Building Materials Management)
#define AppName "ميزان - مركز المليحة لمواد البناء"
#define AppVersion "1.0.0"
#define SrcDir "..\build\windows\x64\runner\Release"

[Setup]
AppId={{6B1F2C4E-9A7D-4E53-8F0A-3D2E5A7C1B90}
AppName={#AppName}
AppVersion={#AppVersion}
AppPublisher=Mizan
DefaultDirName={autopf}\Mizan
DefaultGroupName=Mizan
OutputDir=..\dist
OutputBaseFilename=Mizan-Setup-{#AppVersion}
Compression=lzma2
SolidCompression=yes
ArchitecturesInstallIn64BitMode=x64compatible
ArchitecturesAllowed=x64compatible
WizardStyle=modern
SetupIconFile=..\windows\runner\resources\app_icon.ico
esourcespp_icon.ico
UninstallDisplayIcon={app}\mizan.exe
PrivilegesRequired=admin
; User data lives in %APPDATA% and is never touched by install/upgrade/uninstall.

[Languages]
Name: "arabic"; MessagesFile: "compiler:Languages\Arabic.isl"
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "إنشاء اختصار على سطح المكتب"; Flags: unchecked

[Files]
Source: "{#SrcDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{group}\ميزان"; Filename: "{app}\mizan.exe"
Name: "{autodesktop}\ميزان"; Filename: "{app}\mizan.exe"; Tasks: desktopicon

[Run]
Filename: "{app}\mizan.exe"; Description: "تشغيل ميزان"; Flags: nowait postinstall skipifsilent
