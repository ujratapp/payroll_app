@echo off
title Save UJRAT to GitHub
cd /d C:\payroll_app
echo.
echo  Saving your Payroll App (UJRAT) to GitHub...
echo.

rem Safety check: the signing key and its password must never go to GitHub
git ls-files | findstr /i /r "\.jks$ \.keystore$ key\.properties$" >nul
if not errorlevel 1 (
  echo  STOP: the signing key or key.properties is being tracked by Git.
  echo  Nothing was uploaded. Take a screenshot and send it to Claude.
  pause
  exit /b 1
)

git add .
git diff --cached --name-only | findstr /i /r "\.jks$ \.keystore$ key\.properties$" >nul
if not errorlevel 1 (
  git reset -q
  echo  STOP: the signing key or key.properties was about to be uploaded.
  echo  Nothing was uploaded. Take a screenshot and send it to Claude.
  pause
  exit /b 1
)

git diff --cached --quiet
if not errorlevel 1 (
  echo  No changes since the last save. Checking GitHub is up to date...
  git push -q
  if errorlevel 1 goto fail
  echo.
  echo  Everything is already saved on GitHub.
  echo.
  pause
  exit /b 0
)

echo  Changed files:
git diff --cached --name-status
echo.
set "MSG="
set /p MSG= What did you change? (short note, or just press Enter): 
if "%MSG%"=="" set "MSG=Update %date% %time:~0,5%"

git commit -q -m "%MSG%"
if errorlevel 1 goto fail
git push -q
if errorlevel 1 goto fail

echo.
echo  Done! Your changes are saved on GitHub.
echo.
pause
exit /b 0

:fail
echo.
echo  Something went wrong. Take a screenshot of this window and send it to Claude.
pause
exit /b 1
