@echo off
rem Records from a terminal into Lectern: record-meeting --help. A terminal waits for a .cmd, not for a window program.
"%~dp0Lectern.exe" --terminal %*
exit /b %ERRORLEVEL%
