@echo off
echo Making the UJRAT package for the other computer...
powershell -NoProfile -ExecutionPolicy Bypass -Command "$d=[Environment]::GetFolderPath('Desktop'); $t=Join-Path $env:TEMP 'UJRAT'; if(Test-Path $t){Remove-Item $t -Recurse -Force}; Copy-Item 'C:\payroll_app\build\windows\x64\runner\Release' $t -Recurse; Rename-Item (Join-Path $t 'payroll_app.exe') 'UJRAT.exe'; Compress-Archive -Path $t -DestinationPath (Join-Path $d 'UJRAT_for_other_PC.zip') -Force; Remove-Item $t -Recurse -Force"
echo.
echo Done! UJRAT_for_other_PC.zip is on your Desktop.
pause
