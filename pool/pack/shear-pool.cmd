@echo off
rem Shear pool. Starts the pool with the Node.js runtime this pack carries, and with no other:
rem runtime\node.exe must be there and must print the version runtime\PIN names. The pool's
rem settings come from the environment (README.txt). The one this launcher adds is the proof
rem verifier this pack carries, as SHEAR_QR_VERIFIER, when that is not set already.
setlocal
if not exist "%~dp0runtime\node.exe" goto :incomplete
if not exist "%~dp0runtime\PIN" goto :incomplete
"%~dp0runtime\node.exe" -v 2>nul | findstr /l /x /g:"%~dp0runtime\PIN" >nul || goto :mismatch
if not defined SHEAR_QR_VERIFIER set "SHEAR_QR_VERIFIER=%~dp0bin\shear-qr-binius-spend.exe"
"%~dp0runtime\node.exe" "%~dp0pool\src\main.js" %*
exit /b %ERRORLEVEL%

:incomplete
echo shear-pool: this pack has no runtime\node.exe or runtime\PIN; unpack the whole pack again 1>&2
exit /b 1

:mismatch
echo shear-pool: runtime\node.exe is not the version runtime\PIN names; unpack the whole pack again 1>&2
exit /b 1
