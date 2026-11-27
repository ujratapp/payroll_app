@echo off
title Make a new UJRAT version
cd /d C:\payroll_app
echo.
echo  This makes a NEW VERSION of UJRAT: Windows, owner phone app, staff phone app (15-20 minutes).
echo  Afterwards: UJRAT - Settings - Publish app update - choose the 3 files.
echo.
if not exist android\key.properties (
  echo  WARNING: no signing key yet. Run "Make signing key.bat" first.
  pause
  exit /b 1
)
powershell -NoProfile -Command "$p='C:\payroll_app\pubspec.yaml'; $t=[IO.File]::ReadAllText($p); $m=[regex]::Match($t,'(?m)^version:\s*(\d+)\.(\d+)\.(\d+)\+(\d+)'); $v=$m.Groups[1].Value+'.'+$m.Groups[2].Value+'.'+([int]$m.Groups[3].Value+1); $b=[int]$m.Groups[4].Value+1; $t=$t.Remove($m.Index,$m.Length).Insert($m.Index,'version: '+$v+'+'+$b); [IO.File]::WriteAllText($p,$t); [IO.File]::WriteAllText($env:TEMP+'\ujrat_ver.txt',$v+'_'+$b)"
set /p VER=<"%TEMP%\ujrat_ver.txt"
echo  New version: %VER%
echo.
echo  Step 1 of 4: Windows program...
taskkill /im payroll_app.exe /f >nul 2>&1
call flutter build windows --release
if errorlevel 1 goto fail
echo.
echo  Step 2 of 4: Owner phone app (UJRAT)...
call flutter build apk --release --target-platform android-arm64 --flavor admin -t lib/main.dart
if errorlevel 1 goto fail
echo.
echo  Step 3 of 4: Staff phone app (UJRAT Staff)...
call flutter build apk --release --target-platform android-arm64 --flavor staff -t lib/main_staff.dart
if errorlevel 1 goto fail
echo.
echo  Step 4 of 4: Packing the files...
powershell -NoProfile -ExecutionPolicy Bypass -Command "$d=Join-Path ([Environment]::GetFolderPath('Desktop')) 'UJRAT release'; New-Item -ItemType Directory -Force $d | Out-Null; $t=Join-Path $env:TEMP 'UJRAT'; if(Test-Path $t){Remove-Item $t -Recurse -Force}; Copy-Item 'C:\payroll_app\build\windows\x64\runner\Release' $t -Recurse; Rename-Item (Join-Path $t 'payroll_app.exe') 'UJRAT.exe'; Compress-Archive -Path $t -DestinationPath (Join-Path $d ('UJRAT_windows_v'+$env:VER+'.zip')) -Force; Remove-Item $t -Recurse -Force; Copy-Item 'C:\payroll_app\build\app\outputs\flutter-apk\app-admin-release.apk' (Join-Path $d ('UJRAT_phone_v'+$env:VER+'.apk')) -Force; Copy-Item 'C:\payroll_app\build\app\outputs\flutter-apk\app-staff-release.apk' (Join-Path $d ('UJRAT_staff_v'+$env:VER+'.apk')) -Force; Start-Process explorer $d"
if errorlevel 1 goto fail
echo.
echo  Done! The folder "UJRAT release" on your Desktop has:
echo     UJRAT_windows_v%VER%.zip,  UJRAT_phone_v%VER%.apk (owner),  UJRAT_staff_v%VER%.apk (staff)
echo  Now open UJRAT - Settings - Publish app update.
echo.
pause
exit /b 0
:fail
echo.
echo  Something went wrong. Take a screenshot of this window and send it to Claude.
pause
exit /b 1
