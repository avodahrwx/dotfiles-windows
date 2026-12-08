@echo off
rem pc: process-compose client for the desktop instance. Adds the port and
rem API token that ~/.config/process-compose/install-tasks.ps1 set up.
rem Git Bash uses the extensionless `pc` next to this file.
process-compose.exe -p 8099 --token-file "%LOCALAPPDATA%\process-compose\api.token" %*
