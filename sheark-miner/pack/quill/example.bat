@echo off
rem ShearK-Miner: start mining on a Shear pool, on mainnet (shear-mainnet-q1).
rem
rem   1. Open your wallet's Flux tab. It shows your claim tag and your worker tag.
rem   2. Put the claim tag after CLAIM_KEY= below. It starts with shc1 and is 87 characters
rem      long. What you mine is claimed by that wallet, and by nobody else.
rem   3. Put the worker tag after WORKER= below (in Flux: Generate worker tag). Your wallet
rem      finds your miner at the pool by it. It is a random name and holds no key; the pool
rem      is told that name and nothing else of you.
rem   4. Put the pool's host after POOL= below, in place of paste-the-pool-host-here. Keep
rem      :3334, the pool's port for miners. The miner connects with TLS (--tls, below), the
rem      pool's certificate checked, on whatever port is put here: never in the clear.
rem   5. Save this file and double-click it.
rem
rem PICKUP_KEY is optional. It is your wallet's pickup key (it starts with shp1). With it,
rem each share's secret is also left at the pool, sealed so that only your wallet opens it,
rem and your wallet fetches it by itself. Without it, your wallet reads the shares file on
rem this machine.
rem
rem The miner says what the pool takes of each share as it starts. It never mines on a pool
rem that takes more than 2 percent. For a lower limit, add  --max-fee 0  (or 0.5, 1, 1.5) to
rem the two shear-k.cmd lines.
rem
rem The miner keeps the secret of every share it finds in a file in your data folder before
rem it sends the share. Your wallet needs it to claim. Keep it, and keep it private.
setlocal

set "CLAIM_KEY=shc1-paste-your-claim-tag-here"
set "WORKER=paste-your-worker-tag-here"
set "PICKUP_KEY="
set "POOL=paste-the-pool-host-here:3334"

if "%CLAIM_KEY:~0,10%"=="shc1-paste" goto :editkey
if "%WORKER:~0,10%"=="paste-your" goto :editworker
if "%POOL:~0,14%"=="paste-the-pool" goto :editpool
if not "%PICKUP_KEY%"=="" goto :pickup
call "%~dp0shear-k.cmd" --pool %POOL% --tls --claim-key %CLAIM_KEY% --worker %WORKER%
goto :done

:pickup
call "%~dp0shear-k.cmd" --pool %POOL% --tls --claim-key %CLAIM_KEY% --worker %WORKER% --pickup-key %PICKUP_KEY%
goto :done

:editkey
echo Open %~nx0 in Notepad and put your wallet's claim tag (shc1...) after CLAIM_KEY=
pause
exit /b 2

:editworker
echo Open %~nx0 in Notepad and put your wallet's worker tag after WORKER=
pause
exit /b 2

:editpool
echo Open %~nx0 in Notepad and put the pool's host after POOL= (host:3334)
pause
exit /b 2

:done
set "rc=%ERRORLEVEL%"
echo.
echo The miner stopped (code %rc%).
pause
exit /b %rc%
