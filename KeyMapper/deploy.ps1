# Build KeyMapper.exe, then replace the running instance and restart it.
# (Building straight onto KeyMapper.exe fails with CS0016 while it is running, so build to %TEMP% first.)
# Usage:  powershell -ExecutionPolicy Bypass -File deploy.ps1
# Note: keep this file ASCII-only (Windows PowerShell 5.1 misreads BOM-less UTF-8).
$ErrorActionPreference = "Stop"
$dir = $PSScriptRoot
$tmp = Join-Path $env:TEMP "keymapper-build"
New-Item -ItemType Directory -Force $tmp | Out-Null

$csc = "$env:WINDIR\Microsoft.NET\Framework64\v4.0.30319\csc.exe"
if (-not (Test-Path $csc)) { $csc = "$env:WINDIR\Microsoft.NET\Framework\v4.0.30319\csc.exe" }
& $csc /nologo /codepage:65001 /target:winexe /optimize+ "/out:$tmp\KeyMapper.exe" `
    /r:System.Windows.Forms.dll /r:System.Drawing.dll /r:System.Web.Extensions.dll (Join-Path $dir "KeyMapper.cs")
if ($LASTEXITCODE -ne 0) { throw "build failed" }

Get-Process KeyMapper -ErrorAction SilentlyContinue | Stop-Process -Force
Start-Sleep -Milliseconds 800
Copy-Item "$tmp\KeyMapper.exe" (Join-Path $dir "KeyMapper.exe") -Force
Start-Process (Join-Path $dir "KeyMapper.exe")
Start-Sleep -Seconds 2
if (Get-Process KeyMapper -ErrorAction SilentlyContinue) { "deployed and running" } else { throw "KeyMapper did not start" }
