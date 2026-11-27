@echo off
title Updating UJRAT
cd /d C:\payroll_app
echo.
echo  Updating UJRAT for Windows. Please wait 2-5 minutes...
echo.
rem Close UJRAT if it is open, otherwise Windows cannot replace it
taskkill /im payroll_app.exe /f >nul 2>&1
call flutter build windows --release
if errorlevel 1 (
  echo.
  echo  Something went wrong. Take a screenshot of this window and send it to Claude.
  pause
  exit /b 1
)
echo.
echo  Putting the UJRAT icon on your desktop...
powershell -NoProfile -Command "$s=(New-Object -ComObject WScript.Shell).CreateShortcut([Environment]::GetFolderPath('Desktop') + '\UJRAT.lnk'); $s.TargetPath='C:\payroll_app\build\windows\x64\runner\Release\payroll_app.exe'; $s.WorkingDirectory='C:\payroll_app\build\windows\x64\runner\Release'; $s.Description='UJRAT'; $s.Save()"
echo.
echo  Done! Close this window and open "UJRAT" from your desktop.
echo.
pause
