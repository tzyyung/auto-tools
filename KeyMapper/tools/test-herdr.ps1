# Real-app check: send one plain middle click into the herdr desktop app (herdr-app.exe)
# and screenshot the window before/after, so you can count how many times the clipboard was pasted.
# WARNING: this pastes the current clipboard into whatever pane has focus in herdr. Do not press Enter afterwards.
# Usage:  powershell -ExecutionPolicy Bypass -File tools\test-herdr.ps1 [-Times 3]
# Note: keep this file ASCII-only (Windows PowerShell 5.1 misreads BOM-less UTF-8).
param([int]$Times = 1, [string]$ProcName = "herdr-app")
$ErrorActionPreference = "Stop"
Add-Type -AssemblyName System.Drawing
Add-Type @"
using System;
using System.Runtime.InteropServices;
public static class T {
  [StructLayout(LayoutKind.Sequential)] public struct RECT { public int L, T, R, B; }
  [StructLayout(LayoutKind.Sequential)] public struct POINT { public int X, Y; }
  [StructLayout(LayoutKind.Sequential)] public struct MOUSEINPUT { public int dx, dy; public uint mouseData, dwFlags, time; public UIntPtr extra; }
  [StructLayout(LayoutKind.Sequential)] public struct KEYBDINPUT { public ushort vk, scan; public uint flags, time; public UIntPtr extra; }
  [StructLayout(LayoutKind.Explicit)] public struct U { [FieldOffset(0)] public MOUSEINPUT mi; [FieldOffset(0)] public KEYBDINPUT ki; }
  [StructLayout(LayoutKind.Sequential)] public struct INPUT { public uint type; public U u; }
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
  [DllImport("user32.dll")] public static extern bool GetCursorPos(out POINT p);
  [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
  [DllImport("user32.dll")] public static extern IntPtr WindowFromPoint(POINT p);
  [DllImport("user32.dll")] public static extern IntPtr GetAncestor(IntPtr h, uint f);
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
  [DllImport("user32.dll")] public static extern uint SendInput(uint n, INPUT[] i, int cb);
  public static void Middle(bool up) {
    INPUT[] a = new INPUT[1]; a[0].type = 0; a[0].u.mi.dwFlags = up ? 0x40u : 0x20u;
    SendInput(1, a, Marshal.SizeOf(typeof(INPUT)));
  }
}
"@

$outDir = Join-Path $env:TEMP "keymapper-verify"
New-Item -ItemType Directory -Force $outDir | Out-Null

$p = Get-Process $ProcName -ErrorAction Stop | Where-Object { $_.MainWindowHandle -ne 0 } | Select-Object -First 1
if (-not $p) { throw "$ProcName has no visible window" }
$h = $p.MainWindowHandle
[void][T]::SetForegroundWindow($h); Start-Sleep -Milliseconds 400
$r = New-Object T+RECT; [void][T]::GetWindowRect($h, [ref]$r)

function Save-Shot([string]$name) {
    $bmp = New-Object System.Drawing.Bitmap ($r.R - $r.L), ($r.B - $r.T)
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.CopyFromScreen($r.L, $r.T, 0, 0, $bmp.Size)
    $path = Join-Path $outDir $name
    $bmp.Save($path, [System.Drawing.Imaging.ImageFormat]::Png)
    $g.Dispose(); $bmp.Dispose()
    $path
}

# click inside the terminal area: 70% across, 65% down
$pt = New-Object T+POINT; $pt.X = [int]($r.L + ($r.R - $r.L) * 0.70); $pt.Y = [int]($r.T + ($r.B - $r.T) * 0.65)
if ([T]::GetAncestor([T]::WindowFromPoint($pt), 2) -ne $h) { throw "herdr window is not under the target point (covered by another window?)" }

$kmLog = Join-Path (Split-Path $PSScriptRoot -Parent) "keymapper.log"
$logLinesBefore = if (Test-Path $kmLog) { @(Get-Content $kmLog -Encoding UTF8).Count } else { 0 }

"before: " + (Save-Shot "herdr_0.png")
$old = New-Object T+POINT; [void][T]::GetCursorPos([ref]$old)
for ($n = 1; $n -le $Times; $n++) {
    [void][T]::SetCursorPos($pt.X, $pt.Y); Start-Sleep -Milliseconds 150
    [T]::Middle($false); Start-Sleep -Milliseconds 60; [T]::Middle($true)
    Start-Sleep -Milliseconds 1000   # longer than double-click time
    "after click ${n}: " + (Save-Shot "herdr_$n.png")
}
[void][T]::SetCursorPos($old.X, $old.Y)

"--- keymapper.log (new lines) ---"
if (Test-Path $kmLog) { Get-Content $kmLog -Encoding UTF8 | Select-Object -Skip $logLinesBefore }
"Expect: one 'Mapped' line per click, and exactly one extra paste per screenshot."
