@echo off
title Make the UJRAT signing key
cd /d C:\payroll_app\android
echo.
if exist ujrat-release.jks (
  echo  A UJRAT signing key already exists. Do NOT make a new one - phones would stop updating.
  pause
  exit /b 0
)
set "KT=keytool"
where keytool >nul 2>&1
if errorlevel 1 set "KT=%ProgramFiles%\Android\Android Studio\jbr\bin\keytool.exe"
if not "%KT%"=="keytool" if not exist "%KT%" (
  echo  Could not find keytool. Take a screenshot and send it to Claude.
  pause
  exit /b 1
)
echo  Choose a password for the UJRAT signing key.
echo  - at least 8 characters, ONLY letters and numbers
echo  - write it down and keep it safe; every phone update needs this key
echo.
set /p KPASS= Password: 
"%KT%" -genkeypair -keystore ujrat-release.jks -storetype PKCS12 -keyalg RSA -keysize 2048 -validity 10000 -alias ujrat -storepass "%KPASS%" -keypass "%KPASS%" -dname "CN=UJRAT, O=Khatri Trading Company, C=IN"
if errorlevel 1 (
  echo  Something went wrong. Take a screenshot and send it to Claude.
  pause
  exit /b 1
)
>key.properties echo storePassword=%KPASS%
>>key.properties echo keyPassword=%KPASS%
>>key.properties echo keyAlias=ujrat
>>key.properties echo storeFile=C:/payroll_app/android/ujrat-release.jks
set "KPASS="
set "BK=%USERPROFILE%\Desktop\UJRAT signing key BACKUP"
if not exist "%BK%" mkdir "%BK%"
copy /y ujrat-release.jks "%BK%\" >nul
copy /y key.properties "%BK%\" >nul
echo.
echo  Done! The signing key is made.
echo  A backup copy is on your Desktop in "UJRAT signing key BACKUP".
echo  Copy that folder to a pen drive or Google Drive, then delete it from the Desktop.
echo.
pause
