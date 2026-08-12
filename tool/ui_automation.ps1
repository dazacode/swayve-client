# Minimal Win32 UI driving for manual verification of the desktop app.
# Not part of the product; it exists so the pairing and sync flow can be
# exercised through the real interface without a person at the keyboard.
#
#   .\ui_automation.ps1 -ProcessId 123 -Action move   -X 0 -Y 0 -W 1300 -H 820
#   .\ui_automation.ps1 -ProcessId 123 -Action click  -X 100 -Y 200
#   .\ui_automation.ps1 -ProcessId 123 -Action type   -Text "ABC123"
param(
    [Parameter(Mandatory = $true)][int]$ProcessId,
    [Parameter(Mandatory = $true)][ValidateSet("move", "click", "type", "focus")][string]$Action,
    [int]$X = 0, [int]$Y = 0, [int]$W = 1300, [int]$H = 820,
    [string]$Text = ""
)

$ErrorActionPreference = "Stop"

Add-Type @"
using System;
using System.Runtime.InteropServices;
public class Ui {
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
  [DllImport("user32.dll")] public static extern bool MoveWindow(IntPtr h, int x, int y, int w, int t, bool repaint);
  [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
  [DllImport("user32.dll")] public static extern void mouse_event(uint f, uint dx, uint dy, uint d, IntPtr e);
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int cmd);
  [StructLayout(LayoutKind.Sequential)] public struct RECT { public int L, T, R, B; }
  public const uint LEFTDOWN = 0x0002, LEFTUP = 0x0004;
}
"@

$handle = (Get-Process -Id $ProcessId).MainWindowHandle
if ($handle -eq [IntPtr]::Zero) { throw "Process $ProcessId has no window" }

switch ($Action) {
    "move" {
        [Ui]::ShowWindow($handle, 9) | Out-Null   # SW_RESTORE
        [Ui]::MoveWindow($handle, $X, $Y, $W, $H, $true) | Out-Null
        [Ui]::SetForegroundWindow($handle) | Out-Null
        Start-Sleep -Milliseconds 600
    }
    "focus" {
        [Ui]::ShowWindow($handle, 9) | Out-Null
        [Ui]::SetForegroundWindow($handle) | Out-Null
        Start-Sleep -Milliseconds 500
    }
    "click" {
        [Ui]::SetForegroundWindow($handle) | Out-Null
        Start-Sleep -Milliseconds 300
        $rect = New-Object Ui+RECT
        [Ui]::GetWindowRect($handle, [ref]$rect) | Out-Null
        [Ui]::SetCursorPos($rect.L + $X, $rect.T + $Y) | Out-Null
        Start-Sleep -Milliseconds 200
        [Ui]::mouse_event([Ui]::LEFTDOWN, 0, 0, 0, [IntPtr]::Zero)
        Start-Sleep -Milliseconds 60
        [Ui]::mouse_event([Ui]::LEFTUP, 0, 0, 0, [IntPtr]::Zero)
        Start-Sleep -Milliseconds 500
    }
    "type" {
        [Ui]::SetForegroundWindow($handle) | Out-Null
        Start-Sleep -Milliseconds 300
        $shell = New-Object -ComObject WScript.Shell
        $shell.SendKeys($Text)
        Start-Sleep -Milliseconds 400
    }
}
Write-Output "ok"
