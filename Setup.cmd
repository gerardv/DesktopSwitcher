@echo off
rem Double-click to set up DesktopSwitcher.
rem Unblocks the files first: a downloaded ZIP marks them "from the internet", which the
rem RemoteSigned execution policy (also used by the scheduled tasks) refuses to run.
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -Command "Get-ChildItem -LiteralPath '%~dp0.' -Recurse -File | Unblock-File; & '%~dp0Setup.ps1'"
echo.
pause
