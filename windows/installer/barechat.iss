; SPDX-License-Identifier: AGPL-3.0-or-later
;
; Inno Setup script for a traditional Windows installer, built on top of
; `flutter build windows --release`'s own output directory (which already
; contains barechat.exe, barechat_core.dll, flutter_windows.dll, and every
; plugin DLL/asset — see windows/CMakeLists.txt's install(FILES ...) rules).
; Requires Inno Setup 6 (ISCC.exe on PATH — `choco install innosetup`).
;
; Usage: ISCC windows\installer\barechat.iss /DMyAppVersion=<version>
; The version is pubspec.yaml's and nothing else's -- it used to be typed into
; this comment as a number, which meant the installer could carry a version the
; package never had. Substitute it instead:
;   $v = (Select-String pubspec.yaml -Pattern '^version:\s*([0-9]+\.[0-9]+\.[0-9]+)').Matches[0].Groups[1].Value
;   ISCC windows\installer\barechat.iss /DMyAppVersion=$v
; (falls back to a placeholder version if /DMyAppVersion isn't passed, so a
; manual local run doesn't require memorizing the flag).

#ifndef MyAppVersion
  #define MyAppVersion "0.0.0-dev"
#endif
#define MyAppName "BareChat"
#define MyAppPublisher "BareChat"
#define MyAppExeName "barechat.exe"
#define MyBuildDir "..\..\build\windows\x64\runner\Release"

[Setup]
; Fixed, randomly-generated AppId — never change this across releases, or
; Windows treats every future version as a different, unrelated app (no
; upgrade-in-place, duplicate Add/Remove Programs entries).
AppId={{B6C1E9B2-6B1A-4B9A-9C7C-6E9E7C1E6E4E}
AppName={#MyAppName}
AppVersion={#MyAppVersion}
AppPublisher={#MyAppPublisher}
DefaultDirName={autopf}\{#MyAppName}
DefaultGroupName={#MyAppName}
UninstallDisplayIcon={app}\{#MyAppExeName}
OutputDir=..\..\build\windows\installer
OutputBaseFilename=BareChat-Setup-{#MyAppVersion}
Compression=lzma2
SolidCompression=yes
WizardStyle=modern
; Per-user install by default (no admin prompt) — matches how most
; independently-distributed (non-Store) Windows chat apps install today.
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "Create a &desktop shortcut"; GroupDescription: "Additional shortcuts:"

[Files]
Source: "{#MyBuildDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{group}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"
Name: "{group}\Uninstall {#MyAppName}"; Filename: "{uninstallexe}"
Name: "{autodesktop}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"; Tasks: desktopicon

[Run]
Filename: "{app}\{#MyAppExeName}"; Description: "Launch {#MyAppName}"; Flags: nowait postinstall skipifsilent
