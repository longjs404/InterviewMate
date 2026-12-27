; InterviewMate Windows 安装包（Inno Setup 6）。CI 里用：ISCC /DAppVersion=2.0.1 /DBuildNumber=12 InterviewMate.iss
#ifndef AppVersion
  #define AppVersion "2.0.1"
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

; 运行环境里没有官方中文语言文件时，安装向导里常见的字改成中文
[Messages]
SetupAppTitle=安装
SetupWindowTitle=安装 - %1
UninstallAppTitle=卸载
UninstallAppFullTitle=卸载 %1
ExitSetupTitle=退出安装
ExitSetupMessage=安装还没有完成。现在退出的话，程序不会被安装。%n%n确定要退出吗？
ButtonBack=< 上一步(&B)
ButtonNext=下一步(&N) >
ButtonInstall=安装(&I)
ButtonOK=确定
ButtonCancel=取消
ButtonYes=是(&Y)
ButtonNo=否(&N)
ButtonFinish=完成(&F)
ButtonBrowse=浏览(&B)…
WizardSelectDir=选择安装位置
SelectDirDesc=要把 [name] 安装到哪里？
SelectDirLabel3=安装程序会把 [name] 安装到下面的文件夹。
SelectDirBrowseLabel=点“下一步”继续。要换一个文件夹，点“浏览”。
WizardSelectTasks=选择附加任务
SelectTasksDesc=还要做哪些事？
SelectTasksLabel2=勾选安装 [name] 时要一起做的事，然后点“下一步”。
WizardReady=准备安装
ReadyLabel1=已经准备好在这台电脑上安装 [name]。
ReadyLabel2a=点“安装”开始安装；要检查或修改设置，点“上一步”。
ReadyLabel2b=点“安装”开始安装。
ReadyMemoDir=安装位置：
ReadyMemoTasks=附加任务：
WizardInstalling=正在安装
InstallingLabel=正在安装 [name]，请稍候。
StatusExtractFiles=正在解压文件…
StatusCreateIcons=正在创建快捷方式…
StatusClosingApplications=正在关闭正在运行的程序…
FinishedHeadingLabel=[name] 安装完成
FinishedLabelNoIcons=已经在这台电脑上装好了 [name]。
FinishedLabel=已经在这台电脑上装好了 [name]，可以从开始菜单打开。
ClickFinish=点“完成”退出安装程序。
ConfirmUninstall=确定要删除 %1 吗？设置、记录和下载的模型会保留。
UninstallStatusLabel=正在从电脑上删除 %1，请稍候。
UninstalledAll=%1 已经从电脑上删除。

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
