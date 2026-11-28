@echo off
rem Call this file from an existing CMD to select this installation.
set "THEOSMAKE_HOME=%~dp0"
set "THEOSMAKE_HOME=%THEOSMAKE_HOME:~0,-1%"
set "THEOS=%THEOSMAKE_HOME:\=/%/theos"
set "PATH=%THEOSMAKE_HOME%\shims;%PATH%"
echo TheosMake environment: %THEOSMAKE_HOME%
