; Instalator Przesyła dla Windows (Inno Setup 6).
; Wersję podaje CI: iscc /DAppVersion=0.1.0 installer\przesyl.iss

#ifndef AppVersion
  #define AppVersion "0.1.0"
#endif

[Setup]
AppId={{6F1C2A4E-8B3D-4F6A-9C2E-1D7B5E3A9F40}
AppName=Przesył
AppVersion={#AppVersion}
AppPublisher=Przesył
DefaultDirName={localappdata}\Programs\Przesyl
DefaultGroupName=Przesył
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
OutputDir=..\dist
OutputBaseFilename=Przesyl-Setup
SetupIconFile=..\windows\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\przesyl.exe
Compression=lzma2
SolidCompression=yes
WizardStyle=modern
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
CloseApplications=yes

[Languages]
Name: "polish"; MessagesFile: "compiler:Languages\Polish.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"

[Files]
Source: "..\build\windows\x64\runner\Release\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{group}\Przesył"; Filename: "{app}\przesyl.exe"
Name: "{group}\Odinstaluj Przesył"; Filename: "{uninstallexe}"
Name: "{autodesktop}\Przesył"; Filename: "{app}\przesyl.exe"; Tasks: desktopicon

[Run]
Filename: "{app}\przesyl.exe"; Description: "{cm:LaunchProgram,Przesył}"; Flags: nowait postinstall skipifsilent

[UninstallRun]
Filename: "{cmd}"; Parameters: "/C taskkill /IM przesyl.exe /F"; Flags: runhidden; RunOnceId: "ZamknijPrzesyl"

[UninstallDelete]
Type: filesandordirs; Name: "{app}"

[Registry]
; Autostart ustawiany przez aplikację; usuwamy go przy odinstalowaniu.
Root: HKCU; Subkey: "Software\Microsoft\Windows\CurrentVersion\Run"; ValueName: "Przesyl"; Flags: uninsdeletevalue dontcreatekey
