@echo off
title Make a fresh UJRAT copy for another business
cd /d C:\payroll_app
echo.
echo  This makes a separate UJRAT for another business, with its OWN empty database.
echo  First make the new Supabase project and run fresh_setup.sql in it.
echo.
set /p BIZ= Business name (e.g. Wrapstick Jaipur): 
set /p SURL= New Supabase Project URL (https://....supabase.co): 
set /p SKEY= New Supabase Publishable key (sb_publishable_...): 
echo.
echo  Step 1 of 3: Building the phone app (5-10 minutes)...
call flutter build apk --release --target-platform android-arm64 --dart-define=SUPA_URL=%SURL% --dart-define=SUPA_KEY=%SKEY%
if errorlevel 1 goto fail
echo.
echo  Step 2 of 3: Building the Windows program...
call flutter build windows --release
if errorlevel 1 goto fail
echo.
echo  Step 3 of 3: Packing everything into a folder on your Desktop...
powershell -NoProfile -ExecutionPolicy Bypass -Command "$n='UJRAT_' + ($env:BIZ -replace '[^A-Za-z0-9]+','_'); $o=Join-Path ([Environment]::GetFolderPath('Desktop')) $n; New-Item -ItemType Directory -Force $o | Out-Null; Copy-Item 'C:\payroll_app\build\app\outputs\flutter-apk\app-release.apk' (Join-Path $o ($n + '_phone.apk')) -Force; $t=Join-Path $env:TEMP 'UJRAT'; if(Test-Path $t){Remove-Item $t -Recurse -Force}; Copy-Item 'C:\payroll_app\build\windows\x64\runner\Release' $t -Recurse; Rename-Item (Join-Path $t 'payroll_app.exe') 'UJRAT.exe'; Set-Content -Path (Join-Path $t 'ujrat_config.txt') -Value @(('url=' + $env:SURL.Trim()), ('key=' + $env:SKEY.Trim())); Compress-Archive -Path $t -DestinationPath (Join-Path $o ($n + '_Windows.zip')) -Force; Remove-Item $t -Recurse -Force; Write-Host ('  Saved in: ' + $o)"
if errorlevel 1 goto fail
echo.
echo  Done! The folder is on your Desktop (phone .apk + Windows .zip).
echo  NOTE: the phone app in C:\payroll_app\build is now THEIR copy.
echo  For your own phone, build again with: flutter build apk --release --target-platform android-arm64
echo.
pause
exit /b 0
:fail
echo.
echo  Something went wrong. Take a screenshot of this window and send it to Claude.
pause
exit /b 1
