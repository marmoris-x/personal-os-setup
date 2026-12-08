@echo off
rem Starter for ~/.claude/scripts/fetch.py (for cmd.exe). PowerShell takes fetch.ps1 next to it,
rem Git Bash takes "fetch": through this file an address with an ampersand would be cut apart.
"{{HOME_CMD}}\.local\share\fetch\venv\Scripts\python.exe" -I -X utf8 "{{HOME_CMD}}\.claude\scripts\fetch.py" %*
exit /b %ERRORLEVEL%
