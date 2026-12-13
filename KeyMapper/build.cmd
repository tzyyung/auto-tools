@echo off
rem Build KeyMapper.exe with the .NET Framework 4.x compiler built into Windows.
set "CSC=%WINDIR%\Microsoft.NET\Framework64\v4.0.30319\csc.exe"
if not exist "%CSC%" set "CSC=%WINDIR%\Microsoft.NET\Framework\v4.0.30319\csc.exe"
"%CSC%" /nologo /codepage:65001 /target:winexe /optimize+ /out:"%~dp0KeyMapper.exe" /r:System.Windows.Forms.dll /r:System.Drawing.dll /r:System.Web.Extensions.dll "%~dp0KeyMapper.cs"
if errorlevel 1 (
  echo BUILD FAILED
  exit /b 1
)
echo OK: %~dp0KeyMapper.exe
