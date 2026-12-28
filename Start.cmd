@echo off
setlocal
title Linux on Windows
echo Linux on Windows. This takes a few seconds to start.
if not exist "%~dp0setup.ps1" (
  echo.
  echo Extract the ZIP first: right-click it and choose Extract All. Then open Start in the new folder.
  echo.
  pause
  exit /b 1
)
set "PWSH="
for %%P in (pwsh.exe) do set "PWSH=%%~$PATH:P"
if not defined PWSH if exist "%ProgramFiles%\PowerShell\7\pwsh.exe" set "PWSH=%ProgramFiles%\PowerShell\7\pwsh.exe"
if not defined PWSH (
  echo.
  echo Setup needs PowerShell 7 from Microsoft. It is free and leaves the PowerShell of Windows as it is.
  choice /c YN /m "Install it now"
  if errorlevel 2 exit /b 1
  winget install --id Microsoft.PowerShell --source winget --accept-source-agreements --accept-package-agreements
)
if not defined PWSH if exist "%LOCALAPPDATA%\Microsoft\WindowsApps\pwsh.exe" set "PWSH=%LOCALAPPDATA%\Microsoft\WindowsApps\pwsh.exe"
if not defined PWSH if exist "%ProgramFiles%\PowerShell\7\pwsh.exe" set "PWSH=%ProgramFiles%\PowerShell\7\pwsh.exe"
if not defined PWSH (
  echo.
  echo PowerShell 7 was not installed. Get it from https://aka.ms/powershell and open Start again.
  echo.
  pause
  exit /b 1
)
"%PWSH%" -NoProfile -ExecutionPolicy Bypass -File "%~dp0setup.ps1" %*
set "CODE=%ERRORLEVEL%"
if "%~1"=="" (
  echo.
  pause
)
exit /b %CODE%
