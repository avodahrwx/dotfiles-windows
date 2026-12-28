@echo off
rem Opens Typora and returns at once, so the shell isn't held until it closes.
start "" "%LOCALAPPDATA%\Programs\Typora\Typora.exe" %*
