# Windows software-rendering UX audit capture script
# Debug exe + FLUTTER_ENGINE_SWITCHES env var (SW rendering), 8 screens
# (login, rooms, chat, composer, settings, settings-dark, window-narrow, window-wide)
$ErrorActionPreference = 'Continue'
$logFile = "C:\headbuild\audit_log.txt"
$imgDir = "C:\headbuild"
trap { "$((Get-Date).ToString('HH:mm:ss.fff')) ERROR: $($_.Exception.Message)" | Out-File $logFile -Append }
"___AUDIT_START___" | Out-File $logFile
$exe = "C:\barechat\build\windows\x64\runner\Debug\barechat.exe"
$result = @()

# Stand address and credentials are injected by sw_render_probe.py from a
# config file outside the repo. Placeholders below are replaced before the
# script is written to the guest.
$hsUrl = "__BARECHAT_HS_URL__"
$username = "__BARECHAT_USERNAME__"
$password = "__BARECHAT_PASSWORD__"

Add-Type -AssemblyName System.Windows.Forms
Add-Type @'
using System;
using System.Runtime.InteropServices;
public class W {
  [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
   [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
   [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr hWnd, IntPtr hWndInsertAfter, int X, int Y, int cx, int cy, uint uFlags);
   [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
  [DllImport("user32.dll")] public static extern void mouse_event(uint dwFlags, uint dx, uint dy, uint dwData, UIntPtr dwExtraInfo);
  [StructLayout(LayoutKind.Sequential)] public struct RECT { public int L, T, R, B; }
}
'@

function Log([string]$m) { $ts = Get-Date -Format "HH:mm:ss.fff"; "$ts $m" | Out-File $logFile -Append }

function Click([int]$x, [int]$y) {
  Log "click ($x,$y)"
  [void][W]::SetCursorPos($x, $y)
  [W]::mouse_event(2, 0, 0, 0, [UIntPtr]::Zero)
  Start-Sleep -Milliseconds 100
  [W]::mouse_event(4, 0, 0, 0, [UIntPtr]::Zero)
  Start-Sleep -Milliseconds 200
}

function ResizeWindow([IntPtr]$hwnd, [int]$width, [int]$height) {
  Log "resize $hwnd -> ${width}x${height}"
  [void][W]::SetWindowPos($hwnd, [IntPtr]::Zero, 0, 0, $width, $height, 0x0006)
  Start-Sleep -Seconds 2
}

function WaitForHwnd([System.Diagnostics.Process]$p, [int]$timeoutSec) {
    for ($i = 0; $i -lt $timeoutSec; $i++) {
        $p.Refresh()
        if ($p.MainWindowHandle -ne 0) { return $p.MainWindowHandle }
        Start-Sleep -Seconds 1
    }
    return 0
}

function Capture([string]$name, [IntPtr]$hwnd) {
  Log "capture $name hwnd=$hwnd"
  [void][W]::SetForegroundWindow($hwnd)
  Start-Sleep -Seconds 1
  $sw = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
  $bmp = New-Object System.Drawing.Bitmap $sw.Width, $sw.Height
  $g = [System.Drawing.Graphics]::FromImage($bmp)
  $g.CopyFromScreen(0, 0, 0, 0, $bmp.Size)
  $path = "$imgDir\$name.png"
  $bmp.Save($path, [System.Drawing.Imaging.ImageFormat]::Png)
  $g.Dispose(); $bmp.Dispose()
  $sz = (Get-Item $path).Length
  $sha = (Get-FileHash $path -Algorithm SHA256).Hash.ToLower()
  Log "$name: $sz bytes sha=$sha"
  "$name`t$sz`t$sha" | Out-File "$imgDir\$name.result.txt"
  return $path
}

# --- Step 0: kill old ---
Log "STEP0: kill old barechat"
Stop-Process -Name barechat -ErrorAction SilentlyContinue
Start-Sleep -Seconds 2

# --- Step 1: launch with SW rendering env vars ---
Log "STEP1: launch with FLUTTER_ENGINE_SWITCHES"
$env:FLUTTER_ENGINE_SWITCHES = "1"
$env:FLUTTER_ENGINE_SWITCH_1 = "enable-software-rendering"
$p = Start-Process -FilePath $exe -PassThru
Log "PID=$($p.Id)"

# --- Step 2: wait for login form ---
Log "STEP2: wait for login form (HWND!=0)"
$hwnd = 0
for ($i = 0; $i -lt 30; $i++) {
  $p.Refresh()
  if ($p.MainWindowHandle -ne 0) { $hwnd = $p.MainWindowHandle; break }
  Start-Sleep -Seconds 1
}
if ($hwnd -eq 0) { Log "FAIL: no login window"; "FAIL: no login window" | Out-File "$imgDir\audit_result.txt"; exit 1 }
Log "HWND=$hwnd"

# --- Step 3: capture SCREEN 1: login ---
Log "STEP3: screen=login"
$r = Capture "sw_01_login" $hwnd
$result += "login|$r"

# --- Step 4: enter credentials ---
Log "STEP4: enter credentials"
[void][W]::SetForegroundWindow($hwnd)
Start-Sleep -Seconds 1
# Homeserver field is focused (blue highlight on pre-filled URL)
[System.Windows.Forms.SendKeys]::SendWait("^a")
Start-Sleep -Milliseconds 400
[System.Windows.Forms.SendKeys]::SendWait($hsUrl)
Start-Sleep -Milliseconds 600
[System.Windows.Forms.SendKeys]::SendWait("{TAB}")
Start-Sleep -Milliseconds 400
[System.Windows.Forms.SendKeys]::SendWait($username)
Start-Sleep -Milliseconds 500
[System.Windows.Forms.SendKeys]::SendWait("{TAB}")
Start-Sleep -Milliseconds 400
[System.Windows.Forms.SendKeys]::SendWait($password)
Start-Sleep -Milliseconds 500
[System.Windows.Forms.SendKeys]::SendWait("{TAB}")
Start-Sleep -Milliseconds 300
[System.Windows.Forms.SendKeys]::SendWait("{ENTER}")
Log "Login clicked"

# --- Step 5: wait for login + SCREEN 2: rooms ---
Log "STEP5: wait for login (up to 30s)"
for ($i = 0; $i -lt 30; $i++) {
  $p.Refresh()
  if ($p.HasExited) { Log "FAIL: exited during login"; "FAIL: exited" | Out-File "$imgDir\audit_result.txt"; exit 1 }
  Start-Sleep -Seconds 1
}
Log "Login wait done"
$h2 = WaitForHwnd $p 5
if ($h2 -eq 0) { $h2 = $hwnd }
Start-Sleep -Seconds 3  # extra settle
$r = Capture "sw_02_rooms" $h2
$result += "rooms|$r"

# --- Step 6: SCREEN 3: open chat ---
Log "STEP6: open a chat (click room list)"
[void][W]::SetForegroundWindow($h2)
Start-Sleep -Seconds 1
Click 100 150
Start-Sleep -Seconds 5
$h3 = $p.MainWindowHandle; if ($h3 -eq 0) { $h3 = $h2 }
$r = Capture "sw_03_chat" $h3
$result += "chat|$r"

# --- Step 7: SCREEN 4: composer ---
Log "STEP7: focus composer area"
[void][W]::SetForegroundWindow($h3)
Start-Sleep -Seconds 1
Click 640 640
Start-Sleep -Seconds 1
$r = Capture "sw_04_composer" $h3
$result += "composer|$r"

# --- Step 8: SCREEN 5: settings ---
Log "STEP8: open settings"
[void][W]::SetForegroundWindow($h3)
Start-Sleep -Seconds 1
# Try sidebar gear icon (left sidebar, around y=400-550)
Click 60 500
Start-Sleep -Seconds 3
$h5 = $p.MainWindowHandle; if ($h5 -eq 0) { $h5 = $h3 }
$r = Capture "sw_05_settings" $h5
$result += "settings|$r"

# --- Step 9: SCREEN 6: settings-dark ---
Log "STEP9: switch to dark theme"
[void][W]::SetForegroundWindow($h5)
Start-Sleep -Seconds 1
Click 900 300
Start-Sleep -Seconds 3
$h6 = $p.MainWindowHandle; if ($h6 -eq 0) { $h6 = $h5 }
$r = Capture "sw_06_settings-dark" $h6
$result += "settings-dark|$r"

# --- Step 10: SCREEN 7: window-narrow (~400px wide) ---
Log "STEP10: resize to narrow window"
ResizeWindow $h6 400 720
Start-Sleep -Seconds 3
$r = Capture "sw_07_window-narrow" $h6
$result += "window-narrow|$r"

# --- Step 11: SCREEN 8: window-wide ---
Log "STEP11: resize to wide window"
ResizeWindow $h6 2560 1080
Start-Sleep -Seconds 3
$r = Capture "sw_08_window-wide" $h6
$result += "window-wide|$r"

# --- Final check ---
$p.Refresh()
Log "FINAL: alive=$(-not $p.HasExited) responding=$($p.Responding) hwnd=$($p.MainWindowHandle)"
$result | Out-File "$imgDir\audit_result.txt" -Encoding UTF8
Log "AUDIT_COMPLETE"
