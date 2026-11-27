@echo off
title Build UJRAT phone app
cd /d C:\payroll_app
echo.
if not exist android\key.properties (
  echo  WARNING: no signing key yet. Run "Make signing key.bat" first for real use.
  echo.
)
powershell -NoProfile -Command "$p='C:\payroll_app\pubspec.yaml'; $t=[IO.File]::ReadAllText($p); $m=[regex]::Match($t,'(?m)^version:\s*(\d+)\.(\d+)\.(\d+)\+(\d+)'); $v=$m.Groups[1].Value+'.'+$m.Groups[2].Value+'.'+([int]$m.Groups[3].Value+1); $b=[int]$m.Groups[4].Value+1; $t=$t.Remove($m.Index,$m.Length).Insert($m.Index,'version: '+$v+'+'+$b); [IO.File]::WriteAllText($p,$t); [IO.File]::WriteAllText($env:TEMP+'\ujrat_ver.txt',$v+'_'+$b)"
set /p VER=<"%TEMP%\ujrat_ver.txt"
echo  Building the UJRAT Staff phone app, version %VER% ... (5-10 minutes)
call flutter build apk --release --target-platform android-arm64 --flavor staff -t lib/main_staff.dart
if errorlevel 1 (
  echo.
  echo  Something went wrong. Take a screenshot of this window and send it to Claude.
  pause
  exit /b 1
)
copy /y build\app\outputs\flutter-apk\app-staff-release.apk "%USERPROFILE%\Desktop\UJRAT_staff_v%VER%.apk" >nul
echo.
echo  Done! "UJRAT_staff_v%VER%.apk" is on your Desktop.
echo  Upload this file in ManageEngine to update all company phones.
echo.
pause
