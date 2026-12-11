; InterviewMate Windows 安装包（Inno Setup 6）。CI 里用：ISCC /DAppVersion=2.0.0 /DBuildNumber=12 InterviewMate.iss
#ifndef AppVersion
  #define AppVersion "2.0.0"
#endif
#ifndef BuildNumber
  #define BuildNumber "0"
#endif

[Setup]
AppId={{8E2B7C4A-5D3F-4E61-9A7B-2F4C6D8E1A35}
AppName=InterviewMate
AppVersion={#AppVersion}.{#BuildNumber}
AppVerName=InterviewMate {#AppVersion} (build {#BuildNumber})
AppPublisher=longjs404
AppPublisherURL=https://github.com/longjs404/InterviewMate
; 装到当前用户目录，不需要管理员权限；设置、记录和模型在 %LOCALAPPDATA%\InterviewMate，卸载时保留
DefaultDirName={localappdata}\Programs\InterviewMate
DisableProgramGroupPage=yes
DisableDirPage=auto
PrivilegesRequired=lowest
OutputDir=..\..\dist
OutputBaseFilename=InterviewMate-Setup-{#AppVersion}
SetupIconFile=..\..\app\windows\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\InterviewMate.exe
Compression=lzma2/max
SolidCompression=yes
WizardStyle=modern
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
CloseApplications=yes
RestartApplications=no

[Languages]
#if FileExists(AddBackslash(CompilerPath) + "Languages\ChineseSimplified.isl")
Name: "zh"; MessagesFile: "compiler:Languages\ChineseSimplified.isl"
#else
Name: "en"; MessagesFile: "compiler:Default.isl"
#endif

[Tasks]
Name: "desktopicon"; Description: "创建桌面快捷方式"; Flags: unchecked
Name: "firewall"; Description: "允许手机通过局域网连接（添加 Windows 防火墙规则，需要管理员确认一次）"
Name: "firewall\public"; Description: "在公用网络（学校、咖啡馆等 Wi-Fi）也允许"; Flags: unchecked

[Files]
Source: "..\..\app\build\windows\x64\runner\Release\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{autoprograms}\InterviewMate"; Filename: "{app}\InterviewMate.exe"; AppUserModelID: "Longjs.InterviewMate"
Name: "{autodesktop}\InterviewMate"; Filename: "{app}\InterviewMate.exe"; Tasks: desktopicon; AppUserModelID: "Longjs.InterviewMate"

[Run]
; 手机连接用 TCP 8796（网页和 WebSocket）和 UDP 8797（自动发现）；规则只放行本程序
Filename: "{cmd}"; Parameters: "/c netsh advfirewall firewall delete rule name=InterviewMate & netsh advfirewall firewall add rule name=InterviewMate dir=in action=allow program=""{app}\InterviewMate.exe"" enable=yes profile=private,domain"; Verb: runas; Flags: shellexec runhidden waituntilterminated; StatusMsg: "正在添加防火墙规则…"; Tasks: firewall and not firewall\public
Filename: "{cmd}"; Parameters: "/c netsh advfirewall firewall delete rule name=InterviewMate & netsh advfirewall firewall add rule name=InterviewMate dir=in action=allow program=""{app}\InterviewMate.exe"" enable=yes profile=any"; Verb: runas; Flags: shellexec runhidden waituntilterminated; StatusMsg: "正在添加防火墙规则…"; Tasks: firewall\public
Filename: "{app}\InterviewMate.exe"; Description: "打开 InterviewMate"; Flags: nowait postinstall skipifsilent

[UninstallRun]
Filename: "{cmd}"; Parameters: "/c netsh advfirewall firewall delete rule name=InterviewMate"; Verb: runas; Flags: shellexec runhidden waituntilterminated; RunOnceId: "DeleteFirewallRule"; Tasks: firewall
