# Opens Typora and returns at once. PowerShell runs this instead of Typora.cmd, whose arguments
# cmd.exe would parse again: an & in a file name would start a second command.
& "$env:LOCALAPPDATA\Programs\Typora\Typora.exe" @args
