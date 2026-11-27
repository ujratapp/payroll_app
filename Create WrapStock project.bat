@echo off
REM Creates the empty WrapStock app project in C:\wrapstock (Android + Windows)
if exist C:\wrapstock\pubspec.yaml (
  echo C:\wrapstock already exists. Nothing to do.
  pause
  exit /b
)
echo Creating the WrapStock project in C:\wrapstock ...
call flutter create --org com.khatri --project-name wrapstock --platforms=android,windows C:\wrapstock
if errorlevel 1 (
  echo.
  echo Something went wrong. Send a screenshot of this window to Claude.
) else (
  echo.
  echo Done. Tell Claude: project created.
)
pause
