@echo off
REM Start the Shear pool on the developer book. Login is a worker name.
REM The locks are Shear's Quantum-Immune Ledger Locks.
REM To mine on it, from another window:
REM   shear-k --network regtest --claim-key ^<shc1...^> --pool 127.0.0.1:3333 --worker rig1 --max-fee 1
REM --max-fee is the most a pool may take of each share you find, in percent (0, 0.5, 1, 1.5
REM or 2). Without it the limit is 2, which no pool may go above, and the miner says what the
REM pool takes as it starts. This pool takes none unless it is started with a fee.
setlocal
set "dir=%~dp0"
:walk
if exist "%dir%pool\src\main.js" goto found
pushd "%dir%.." >nul 2>&1
if errorlevel 1 goto missing
set "next=%cd%\"
popd
if /i "%next%"=="%dir%" goto missing
set "dir=%next%"
goto walk
:found
cd /d "%dir%"
set SHEAR_NETWORK=shear-regtest-q1
set SHEAR_STRATUM=3333
node pool\src\main.js
exit /b %ERRORLEVEL%
:missing
echo pool\src\main.js not found 1>&2
exit /b 1
