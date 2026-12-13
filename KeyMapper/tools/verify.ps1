# Automated verification of KeyMapper against the MouseProbe test window.
# Requires KeyMapper.exe to be running (use ..\deploy.ps1 first).
# Temporarily adds a mouse rule for MouseProbe.exe to keymap.json and always restores it.
# Usage:  powershell -ExecutionPolicy Bypass -File tools\verify.ps1 [-Clicks 5] [-GapMs 700]
# Note: keep this file ASCII-only (Windows PowerShell 5.1 misreads BOM-less UTF-8).
param([int]$Clicks = 5, [int]$GapMs = 700)
$ErrorActionPreference = "Stop"

$toolsDir = $PSScriptRoot
$kmDir    = Split-Path $toolsDir -Parent
$workDir  = Join-Path $env:TEMP "keymapper-verify"
$cfgPath  = Join-Path $kmDir "keymap.json"
$utf8Bom  = New-Object System.Text.UTF8Encoding $true
New-Item -ItemType Directory -Force $workDir | Out-Null

if (-not (Get-Process KeyMapper -ErrorAction SilentlyContinue)) { throw "KeyMapper.exe is not running. Run deploy.ps1 first." }

# ---- build probe ----
$probeExe = Join-Path $workDir "MouseProbe.exe"
$csc = "$env:WINDIR\Microsoft.NET\Framework64\v4.0.30319\csc.exe"
& $csc /nologo /codepage:65001 /target:winexe "/out:$probeExe" /r:System.Windows.Forms.dll /r:System.Drawing.dll (Join-Path $toolsDir "MouseProbe.cs")
if ($LASTEXITCODE -ne 0) { throw "MouseProbe build failed" }

Add-Type @"
using System;
using System.Runtime.InteropServices;
public static class V {
  [StructLayout(LayoutKind.Sequential)] public struct RECT { public int L, T, R, B; }
  [StructLayout(LayoutKind.Sequential)] public struct POINT { public int X, Y; }
  [StructLayout(LayoutKind.Sequential)] public struct MOUSEINPUT { public int dx, dy; public uint mouseData, dwFlags, time; public UIntPtr extra; }
  [StructLayout(LayoutKind.Sequential)] public struct KEYBDINPUT { public ushort vk, scan; public uint flags, time; public UIntPtr extra; }
  [StructLayout(LayoutKind.Explicit)] public struct U { [FieldOffset(0)] public MOUSEINPUT mi; [FieldOffset(0)] public KEYBDINPUT ki; }
  [StructLayout(LayoutKind.Sequential)] public struct INPUT { public uint type; public U u; }
  [DllImport("user32.dll")] public static extern uint SendInput(uint n, INPUT[] i, int cb);
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
  [DllImport("user32.dll")] public static extern bool GetCursorPos(out POINT p);
  [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
  public static void Key(ushort vk, bool up) {
    INPUT[] a = new INPUT[1]; a[0].type = 1; a[0].u.ki.vk = vk;
    a[0].u.ki.flags = (up ? 2u : 0u) | ((vk == 0x5B || vk == 0x5C) ? 1u : 0u);
    SendInput(1, a, Marshal.SizeOf(typeof(INPUT)));
  }
  public static void Middle(bool up) {
    INPUT[] a = new INPUT[1]; a[0].type = 0; a[0].u.mi.dwFlags = up ? 0x40u : 0x20u;
    SendInput(1, a, Marshal.SizeOf(typeof(INPUT)));
  }
}
"@

function Send-Combo([int[]]$mods, [int]$key) {
    foreach ($m in $mods) { [V]::Key($m, $false); Start-Sleep -Milliseconds 30 }
    [V]::Key($key, $false); Start-Sleep -Milliseconds 40
    [V]::Key($key, $true);  Start-Sleep -Milliseconds 30
    for ($i = $mods.Count - 1; $i -ge 0; $i--) { [V]::Key($mods[$i], $true); Start-Sleep -Milliseconds 30 }
    Start-Sleep -Milliseconds 250
}

$original = [System.IO.File]::ReadAllText($cfgPath, [System.Text.Encoding]::UTF8)
if ($original -notmatch '"mouseMappings": \[') { throw "keymap.json has no '""mouseMappings"": [' to insert the test rule into" }
$log = Join-Path $workDir "probe.log"
if (Test-Path $log) { Remove-Item $log }
$p = $null
try {
    $rule = '{ "from": "Middle", "to": "Shift+Middle", "processes": ["MouseProbe.exe"], "note": "verify.ps1" },'
    [System.IO.File]::WriteAllText($cfgPath, $original.Replace('"mouseMappings": [', '"mouseMappings": [' + "`n    " + $rule), $utf8Bom)
    Start-Sleep -Milliseconds 1500   # KeyMapper reloads keymap.json automatically

    # probe must start AFTER KeyMapper so its LL hook sees raw + injected events
    $p = Start-Process $probeExe -ArgumentList "`"$log`"" -PassThru
    for ($i = 0; $i -lt 50; $i++) { Start-Sleep -Milliseconds 100; $p.Refresh(); if ($p.MainWindowHandle -ne 0) { break } }
    Start-Sleep -Milliseconds 500
    $h = $p.MainWindowHandle
    [void][V]::SetForegroundWindow($h); Start-Sleep -Milliseconds 300

    # mouse: N plain middle clicks in the probe window
    $r = New-Object V+RECT; [void][V]::GetWindowRect($h, [ref]$r)
    $old = New-Object V+POINT; [void][V]::GetCursorPos([ref]$old)
    [void][V]::SetCursorPos([int](($r.L + $r.R) / 2), [int](($r.T + $r.B) / 2)); Start-Sleep -Milliseconds 150
    for ($i = 0; $i -lt $Clicks; $i++) { [V]::Middle($false); Start-Sleep -Milliseconds 60; [V]::Middle($true); Start-Sleep -Milliseconds $GapMs }
    [void][V]::SetCursorPos($old.X, $old.Y)

    # keyboard
    for ($i = 0; $i -lt 3; $i++) { Send-Combo @(0xA4) 0x43 }   # Alt+C       -> Ctrl+C (x3)
    for ($i = 0; $i -lt 2; $i++) { Send-Combo @(0x5B) 0x43 }   # Win+C       -> Ctrl+C (x2)
    Send-Combo @(0xA4, 0xA0) 0x5A                               # Alt+Shift+Z -> Ctrl+Y (x1)
    Start-Sleep -Milliseconds 500
}
finally {
    if ($p) { Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue }
    [System.IO.File]::WriteAllText($cfgPath, $original, $utf8Bom)
    "(keymap.json restored)"
}

# ---------------- analysis ----------------
$lines = Get-Content $log -Encoding UTF8
$MAGIC = "0x4B4D4150"
function Count-W([string]$pattern) { @($lines | Where-Object { $_ -match "WndProc" -and $_ -match $pattern }).Count }

$results = New-Object System.Collections.ArrayList
function Check([string]$name, $actual, $expected) {
    [void]$results.Add([pscustomobject]@{ Result = $(if ($actual -eq $expected) { "PASS" } else { "FAIL" }); Check = $name; Actual = $actual; Expected = $expected })
}
function Info([string]$name, $actual) {
    [void]$results.Add([pscustomobject]@{ Result = "info"; Check = $name; Actual = $actual; Expected = "-" })
}

Check "mouse: raw MBUTTONDOWN leaked to window"     (Count-W "WM_MBUTTONDOWN.*extra=0x0$") 0
Check "mouse: raw MBUTTONUP leaked to window"       (Count-W "WM_MBUTTONUP.*extra=0x0$") 0
Check "mouse: injected DOWN/DBLCLK with Shift"      (Count-W "WM_MBUTTON(DOWN|DBLCLK)\s+MK_SHIFT=True.*extra=$MAGIC") $Clicks
Check "mouse: injected MBUTTONUP with Shift"        (Count-W "WM_MBUTTONUP\s+MK_SHIFT=True.*extra=$MAGIC") $Clicks
Check "mouse: MBUTTONDOWN without Shift"            (Count-W "WM_MBUTTONDOWN\s+MK_SHIFT=False") 0
Info  "mouse: of which DBLCLK (clicks within double-click time)" (Count-W "WM_MBUTTONDBLCLK")
Check "key: C with Alt leaked to window"            (Count-W "KEYDOWN\s+C\s+Ctrl=False Alt=True") 0
Check "key: raw C (extra=0) leaked to window"       (Count-W "KEYDOWN\s+C\s.*extra=0x0$") 0
Check "key: Ctrl+C delivered (Alt+C x3, Win+C x2)"  (Count-W "WM_KEYDOWN\s+C\s+Ctrl=True Alt=False.*extra=$MAGIC") 5
Check "key: Ctrl+Y delivered (Alt+Shift+Z x1)"      (Count-W "WM_KEYDOWN\s+Y\s+Ctrl=True Alt=False.*extra=$MAGIC") 1
Check "key: raw Z leaked to window"                 (Count-W "KEYDOWN\s+Z\s") 0

# latency: raw event in LL hook -> first KeyMapper-injected event after it (hook timeout shows up as ~300ms)
$maxLat = 0; $pending = $null
foreach ($l in $lines) {
    if ($l -notmatch "^\s*(\d+)ms\s+LL-hook") { continue }
    $t = [int]$Matches[1]
    if ($l -match "extra=0x0$" -and ($l -match "MBUTTON DOWN" -or $l -match "KEY C\s+DOWN" -or $l -match "KEY Z\s+DOWN")) { $pending = $t }
    elseif ($pending -ne $null -and $l -match "extra=$MAGIC") { $lat = $t - $pending; if ($lat -gt $maxLat) { $maxLat = $lat }; $pending = $null }
}
[void]$results.Add([pscustomobject]@{ Result = $(if ($maxLat -lt 100) { "PASS" } else { "FAIL" }); Check = "latency raw -> injected, max ms (timeout ~300)"; Actual = $maxLat; Expected = "< 100" })

$results | Format-Table -AutoSize
"probe log: $log"
$failed = @($results | Where-Object { $_.Result -eq "FAIL" }).Count
if ($failed -gt 0) { "RESULT: $failed check(s) FAILED"; exit 1 } else { "RESULT: ALL PASS" }
