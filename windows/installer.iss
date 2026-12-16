; noType Windows 安装包。装到当前用户目录，不需要管理员权限
#ifndef Version
  #define Version "0.1.0"
#endif
[Setup]
AppId={{6B0E5B7E-5C1B-4B7B-9C53-3E1B7F0A9D21}
AppName=noType
AppVersion={#Version}
AppPublisher=noType
AppPublisherURL=https://github.com/Yohann1024/noType
DefaultDirName={localappdata}\Programs\noType
DisableDirPage=yes
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0.17763
OutputDir=out
OutputBaseFilename=noType-Setup-{#Version}
SetupIconFile=NoType\noType.ico
UninstallDisplayIcon={app}\noType.exe
Compression=lzma2/max
SolidCompression=yes
WizardStyle=modern
CloseApplications=force
RestartApplications=no
[Languages]
Name: "zh"; MessagesFile: "ChineseSimplified.isl"
[Files]
Source: "publish\*"; DestDir: "{app}"; Flags: recursesubdirs ignoreversion
[InstallDelete]
Type: files; Name: "{app}\*.dll"
[Icons]
Name: "{autoprograms}\noType"; Filename: "{app}\noType.exe"
Name: "{autodesktop}\noType"; Filename: "{app}\noType.exe"; Tasks: desktop
[Tasks]
Name: desktop; Description: "在桌面放一个快捷方式"
[Run]
Filename: "{app}\noType.exe"; Description: "打开 noType"; Flags: nowait postinstall
[UninstallRun]
Filename: "{sys}\taskkill.exe"; Parameters: "/im noType.exe /f"; Flags: runhidden; RunOnceId: "stop"
[Registry]
Root: HKCU; Subkey: "Software\Microsoft\Windows\CurrentVersion\Run"; ValueType: none; ValueName: "noType"; Flags: uninsdeletevalue dontcreatekey
