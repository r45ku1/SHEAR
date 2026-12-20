@echo off
rem Shear Sentinel. Starts the node with the Node.js runtime this pack carries, and with no other:
rem runtime\node.exe must be there and must print the version runtime\PIN names. It sets nothing
rem in the environment and adds no option: what you pass is what the node gets (see --help).
setlocal
if not exist "%~dp0runtime\node.exe" goto :incomplete
if not exist "%~dp0runtime\PIN" goto :incomplete
"%~dp0runtime\node.exe" -v 2>nul | findstr /l /x /g:"%~dp0runtime\PIN" >nul || goto :mismatch
"%~dp0runtime\node.exe" "%~dp0sentinel\bin\shear-sentinel.js" %*
exit /b %ERRORLEVEL%

:incomplete
echo shear-sentinel: this pack has no runtime\node.exe or runtime\PIN; unpack the whole pack again 1>&2
exit /b 1

:mismatch
echo shear-sentinel: runtime\node.exe is not the version runtime\PIN names; unpack the whole pack again 1>&2
exit /b 1
