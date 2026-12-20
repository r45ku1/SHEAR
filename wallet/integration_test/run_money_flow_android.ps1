# Money-flow GUI leg on the owner's phone over adb, from the laptop.
# Windows PowerShell 5.1. Runs money_flow_gui_test.dart with `flutter drive
# --profile` from a PROFILE APK (the frame gate judges profile and release
# only) under a TEST id: com.shear.shear_wallet plus -Suffix, never the bare
# production id. The production app on the phone is never installed over,
# uninstalled or read.
#
#   1. arguments; the test id is checked (ends with -Suffix, is not the
#      production id) before anything else;
#   2. tools (flutter, adb, ssh, scp) and free memory (>= -MinFreeMB);
#   3. the arm64 native libs in wallet\android\app\src\main\jniLibs\arm64-v8a
#      (libshear_admit.so, libsodium.so, libshear_v3.so; green24 on the pool
#      builds them): a missing one fails the run, named;
#   4. the phone: attached and authorized, and no package holds the test id;
#   5. the ssh tunnel (money_flow_android_tunnel.ps1, by alias), `adb reverse
#      tcp:<port> tcp:<local tunnel port>`, then a preflight on the phone:
#      `adb shell curl` GET /stats on the reversed port must answer HTTP 200;
#   6. -RefreshHz 60: the refresh settings are read and recorded, set to
#      60 Hz, and put back in finally (a key that read `null` is deleted);
#   7. the profile APK (gradle app:assembleProfile, the walk's steps:
#      -Ptarget, -PshearIdSuffix, the dart-defines, native build tasks
#      skipped), its id checked with aapt2;
#   8. the seed: scp into the run's temp folder, then, once flutter drive has
#      installed the test app, written into the test app's own files folder
#      through `run-as` on stdin (never on a command line); the test deletes
#      it after reading. run-as needs a debuggable APK: Flutter's profile
#      build type is made from debug, so it should be; a run that cannot
#      write the seed says so;
#   9. flutter drive --profile; free memory on the laptop and the test app's
#      TOTAL PSS (dumpsys meminfo, test id only) are polled every 5 s;
#   finally, always: refresh settings restored, `adb reverse --remove` of each
#   port this run added, the test id uninstalled (after the id check again),
#   the tunnel stopped by its recorded process id, the temp folder deleted.
#
# -DebugBuild builds a debug APK and drives it without --profile (the frame
# gate then prints "FRAME GATE: debug build, not measured" and fails).
# -DryRun runs steps 1-4 (the libs as a presence check only; no build, no
# install, no host contacted) and prints the refresh get/put/restore commands.
# -BuildOnly builds the APK (step 7 with placeholder ports and dest, the
# test target and the test id), checks its id with aapt2 and that
# lib/arm64-v8a holds libshear_admit.so, libsodium.so and libshear_v3.so,
# and prints the build time. It never calls adb (attached phone or not),
# installs nothing and contacts no host.
# -CheckpointB64 is the fixture's checkpointB64, required with -Mode bare.
# With no phone attached a dry run ends with
#   NO DEVICE: plug the phone in and allow USB debugging
# and a non-zero exit code. Until this leg has run green on the phone, a dry
# run ends with the PENDING android-leg line.
#
# Options, each "-Name value" (or -Name:value), and the three switches; the
# names and defaults are in the table below, read by Read-RunnerOptions.
$ErrorActionPreference = 'Stop'
# r46e (CA P3-1, PA46e-2, PSA46e-H1, FUX46e P3-2): an error nothing handled (a
# throw of the tunnel module, a cmdlet that did not find a folder) ended the
# run with PowerShell's own error view: the message (a cmdlet names the path
# it could not find) and "At <full script path>:<line>", past the filter. The
# filter is loaded first, before any other statement; if it does not load,
# the run stops with fixed words. From there on:
#   - the main try below has a catch: one REFUSED line, the message through
#     Hide-HostAddress and no position text, rc 2 as Stop-Run's default; the
#     finally still restores the phone, stops the tunnel and prints the RC
#     line;
#   - the trap ends the run the same way on an error outside that try (or
#     inside its finally).
# -Mode is checked in step 1 (a ValidateSet made PowerShell report a bad value
# itself, before the filter was loaded).
try { . (Join-Path $PSScriptRoot 'run_host_filter.ps1') } catch { Write-Output 'MONEY_FLOW_ANDROID REFUSED: run_host_filter.ps1 did not load'; exit 2 }
trap { Write-Output (Hide-HostAddress "MONEY_FLOW_ANDROID REFUSED: $($_.Exception.Message)"); exit 2 }
# r46e: a parameter typed [int] or [switch] made PowerShell refuse a bad value
# itself, in its own error view, before the trap above existed.
# r46f (PA46f-3, CA46f-2): so did ANY declared parameter given no value
# ("-Serial" as the last word), with this script's full path. The script
# declares no parameters: every option is read from $args by
# Read-RunnerOptions (run_host_filter.ps1), here, after the trap. Names and
# values are as before (whole names only, no short forms; nothing is
# positional); the switches also as -Name:$true / -Name:$false. A missing or
# bad value, a name given twice or an argument that is not known is kept in
# $argFault and refused as step 1's first check, through Stop-Run.
$opt = Read-RunnerOptions $args ([ordered]@{
  Alias = 'shear-pool'
  RemoteRpcPort = 0
  RemoteProbePort = 0
  RemoteSeedPath = ''
  Bob = ''
  Mode = 'own-node'
  SendShe = '0.1'
  AliceSpendable = ''
  CheckpointB64 = ''
  RefreshHz = 0
  Serial = ''
  Suffix = '.moneyflowtest'
  Flutter = 'flutter'
  Adb = ''
  MinFreeMB = 1536
  DriveLimitMin = 60
  DebugBuild = $false
  DryRun = $false
  BuildOnly = $false
})
foreach ($n in @($opt.Keys)) { Set-Variable -Name $n -Value $opt[$n] }
. (Join-Path $PSScriptRoot 'money_flow_android_tunnel.ps1')

# r46e: with 'Continue', a native command's stderr that is not redirected
# goes straight to the console, past the filter (taskkill names a process id,
# aapt2 the APK by its full path). Every call below sends it somewhere: 2>&1
# into text that is printed through the filter, 2>$null, or *> a file or
# $null.
function Invoke-Native([scriptblock]$Call) {
  $saved = $ErrorActionPreference
  $ErrorActionPreference = 'Continue'
  try { & $Call } finally { $ErrorActionPreference = $saved }
}

$kProductionId = 'com.shear.shear_wallet'
# r46d (PA46d-3, PSA46d-H2, FUX46d P3-2): every line this runner prints that
# carries a value (-Flutter as a full path, -Serial as an address, a tool's
# answer) goes through Hide-HostAddress whole: in these two, and at each
# Write-Output below. A line of fixed words needs no filter.
function Write-Step([string]$text) { Write-Output "MONEY_FLOW_ANDROID $(Hide-HostAddress $text)" }
function Stop-Run([string]$why, [int]$code = 2) { Write-Output "MONEY_FLOW_ANDROID REFUSED: $(Hide-HostAddress $why)"; $script:rc = $code; exit $code }
# Get-NoSummaryTail and Hide-HostAddress come from run_host_filter.ps1 (loaded
# first, above): one copy for every runner (round 46).
function Get-FreeMB { [int]((Get-CimInstance Win32_OperatingSystem).FreePhysicalMemory / 1024) }

# The only package this script may ever install, uninstall or read.
function Assert-TestId([string]$id) {
  if ([string]::IsNullOrWhiteSpace($Suffix) -or -not $Suffix.StartsWith('.') -or $Suffix.Length -lt 2) { return $false }
  if ($id -eq $kProductionId) { return $false }
  if (-not $id.EndsWith($Suffix)) { return $false }
  if ($id -ne "$kProductionId$Suffix") { return $false }
  return $true
}

# Every adb call has a time limit. On the first phone run (5 Dec) a wedged adb
# server hung `dumpsys meminfo` in the poll, and then `settings delete` in the
# finally block, so the run never cleaned up and a forced refresh setting was
# left on the phone. A call past its limit is stopped by its own process id,
# counted in $script:adbTimeouts, and returns no lines with $LASTEXITCODE 124.
# adb joins the words after `shell` into one device command, so a shell
# command may be passed as one string. -StdInFile feeds a file on stdin.
$script:adbTimeouts = 0
function Invoke-Adb([string[]]$AdbArgs, [int]$TimeoutSec = 30, [string]$StdInFile = '') {
  $out = [System.IO.Path]::GetTempFileName()
  $err = [System.IO.Path]::GetTempFileName()
  try {
    $sp = @{ FilePath = $Adb; ArgumentList = $AdbArgs; NoNewWindow = $true; PassThru = $true
      RedirectStandardOutput = $out; RedirectStandardError = $err }
    if ($StdInFile) { $sp.RedirectStandardInput = $StdInFile }
    $p = Start-Process @sp
    $null = $p.Handle
    if (-not $p.WaitForExit($TimeoutSec * 1000)) {
      Invoke-Native { & taskkill /PID $p.Id /T /F *> $null }
      $script:adbTimeouts++
      $what = ($AdbArgs | Where-Object { $_ -ne '-s' -and $_ -ne $Serial } | Select-Object -First 4) -join ' '
      Write-Step "adb call stopped after $TimeoutSec s (no answer): adb $what" | Out-Host
      $global:LASTEXITCODE = 124
      return @()
    }
    $p.WaitForExit()
    $global:LASTEXITCODE = $p.ExitCode
    return @(Get-Content $out)
  } finally {
    Remove-Item $out, $err -ErrorAction SilentlyContinue
  }
}

function Get-Packages {
  (Invoke-Adb @('-s', $Serial, 'shell', 'pm', 'list', 'packages', '-u', 'com.shear')) -replace '^package:', '' |
    ForEach-Object { $_.Trim() } | Where-Object { $_ }
}

# Refresh settings forced by -RefreshHz, as [namespace, key, value at N Hz].
# peak/min_refresh_rate are AOSP; refresh_rate_mode is Samsung One UI
# (0 = standard 60 Hz, 1 = adaptive, 2 = high). Unverified on the S24 Ultra
# until a device run reads them.
function Get-RefreshKeys([int]$hz) {
  $mode = if ($hz -le 60) { '0' } else { '2' }
  return @(
    @('system', 'peak_refresh_rate', "$hz.0"),
    @('system', 'min_refresh_rate', "$hz.0"),
    @('secure', 'refresh_rate_mode', $mode)
  )
}

# The value, or '<no answer>' when the read timed out (never mistaken for a
# value, so a restore is never judged done on a read that did not happen).
function Read-Setting([string]$ns, [string]$key) {
  $lines = Invoke-Adb @('-s', $Serial, 'shell', 'settings', 'get', $ns, $key)
  if ($LASTEXITCODE -eq 124) { return '<no answer>' }
  "$($lines | Select-Object -First 1)".Trim()
}

# The test app's TOTAL PSS in KB from dumpsys meminfo (test id only), or 0.
function Get-TestAppPssKb {
  if (-not (Assert-TestId $pkg)) { return 0 }
  $text = (Invoke-Adb @('-s', $Serial, 'shell', 'dumpsys', 'meminfo', $pkg) 15) -join "`n"
  $m = [regex]::Match($text, 'TOTAL PSS:\s+(\d+)')
  if (-not $m.Success) { $m = [regex]::Match($text, '(?m)^\s*TOTAL\s+(\d+)') }
  if ($m.Success) { return [int64]$m.Groups[1].Value }
  return 0
}

# Runs a native command with its output in $LogFile, polling free memory every
# 5 s; below the floor the whole process tree is stopped. $OnTick runs each
# poll. Past -LimitMin minutes the tree is stopped too (on the first phone run
# flutter drive waited on request_data after the test had failed, and never
# exited). Returns the exit code (3 when stopped for memory, 5 at the time
# limit, 4 when [StopIf] gives a reason); its own lines go to the host so
# they never mix into that value.
function Invoke-Watched([string]$File, [string[]]$Arguments, [string]$WorkDir, [string]$LogFile, [scriptblock]$OnTick = $null, [int]$LimitMin = 60, [scriptblock]$StopIf = $null) {
  $p = Start-Process -FilePath $File -ArgumentList $Arguments -WorkingDirectory $WorkDir -PassThru -NoNewWindow `
    -RedirectStandardOutput $LogFile -RedirectStandardError "$LogFile.err"
  $null = $p.Handle
  $deadline = (Get-Date).AddMinutes($LimitMin)
  while (-not $p.HasExited) {
    Start-Sleep -Seconds 5
    if ((Get-Date) -gt $deadline) {
      Write-Step "ABORT: still running after $LimitMin min; stopping the process tree" | Out-Host
      Invoke-Native { & taskkill /PID $p.Id /T /F *> $null }
      $p.WaitForExit()
      return 5
    }
    $free = Get-FreeMB
    if ($free -lt $script:minFree) { $script:minFree = $free }
    if ($free -lt $MinFreeMB) {
      Write-Step "ABORT: free memory $free MB fell below $MinFreeMB MB; stopping the process tree" | Out-Host
      Invoke-Native { & taskkill /PID $p.Id /T /F *> $null }
      $p.WaitForExit()
      return 3
    }
    if ($StopIf) {
      $why = & $StopIf
      if ($why) {
        Write-Step "ABORT: $why; stopping the process tree" | Out-Host
        Invoke-Native { & taskkill /PID $p.Id /T /F *> $null }
        $p.WaitForExit()
        return 4
      }
    }
    if ($OnTick) { & $OnTick | Out-Host }
  }
  $p.WaitForExit()
  return $p.ExitCode
}

$kNativeLibs = @('libshear_admit.so', 'libsodium.so', 'libshear_v3.so')

# Step 7: the APK under the test id from the plain KEY=VALUE defines (gradle
# takes each base64 encoded, comma separated). pub get keeps pubspec.lock as
# it is (--enforce-lockfile fails rather than rewrite it). Returns the path.
function Build-TestApk([string[]]$plain) {
  $script:logDir = Join-Path $wallet 'build\money-flow-android'
  New-Item -ItemType Directory -Force -Path $script:logDir | Out-Null
  $defines = $plain | ForEach-Object { [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($_)) }
  Write-Step 'step 7: pub get (--enforce-lockfile)' | Out-Host
  Invoke-Native { Push-Location $wallet; try { & $Flutter pub get --enforce-lockfile *> $null } finally { Pop-Location } }
  $pubRc = $LASTEXITCODE
  if ($pubRc -ne 0) {
    $ver = "$(Invoke-Native { & $Flutter --version 2>$null } | Select-Object -First 1)".Trim()
    Stop-Run "flutter pub get --enforce-lockfile failed (rc $pubRc): pubspec.lock does not fit this SDK ($ver); use the Flutter the lock was made with (CI pins 3.44.6) via -Flutter"
  }
  # The gradle wrapper is git-ignored (wallet/android/.gitignore): Flutter
  # writes it on a tree's first Android build, so a fresh checkout has none.
  $gradlew = Join-Path $wallet 'android\gradlew.bat'
  if (-not (Test-Path $gradlew)) {
    Write-Step 'step 7: no gradle wrapper in this tree: flutter build apk --config-only writes it' | Out-Host
    Invoke-Native { Push-Location $wallet; try { & $Flutter build apk --config-only --no-pub *> $null } finally { Pop-Location } }
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path $gradlew)) { Stop-Run "no gradle wrapper (android\gradlew.bat), and flutter build apk --config-only did not write it (rc $LASTEXITCODE)" }
  }
  $task = if ($DebugBuild) { 'app:assembleDebug' } else { 'app:assembleProfile' }
  Write-Step "step 7: gradle $task (test target, test id, native build tasks skipped)" | Out-Host
  $gradleRc = Invoke-Watched $gradlew @(
    $task, '-Ptarget=integration_test/money_flow_gui_test.dart', "-PshearIdSuffix=$Suffix",
    "-Pdart-defines=$($defines -join ',')", '-x', 'buildShearAdmitSo', '-x', 'buildLibsodiumSo', '-x', 'buildShearV3So',
    '--console=plain') (Join-Path $wallet 'android') (Join-Path $script:logDir 'gradle.log')
  if ($gradleRc -ne 0) { Stop-Run "gradle build failed (rc $gradleRc; wallet\build\money-flow-android\gradle.log)" $(if ($gradleRc -eq 3) { 3 } else { 2 }) }
  $apk = Join-Path $wallet "build\app\outputs\flutter-apk\app-$buildType.apk"
  if (-not (Test-Path $apk)) { Stop-Run "gradle finished but app-$buildType.apk is not in build\app\outputs\flutter-apk" }
  $sdk = if ($env:ANDROID_HOME) { $env:ANDROID_HOME } else { Join-Path $env:LOCALAPPDATA 'Android\Sdk' }
  # r46e: an SDK with no build-tools folder reaches the refusal below (the
  # lookup used to throw, naming the folder by its full path).
  $aapt = Get-ChildItem (Join-Path $sdk 'build-tools') -Recurse -Filter aapt2.exe -ErrorAction SilentlyContinue | Sort-Object FullName | Select-Object -Last 1
  if (-not $aapt) { Stop-Run 'aapt2 not found in the Android SDK build-tools (set ANDROID_HOME)' }
  $built = "$(Invoke-Native { & $aapt.FullName dump packagename $apk 2>$null })".Trim()
  if ($built -ne $pkg -or -not (Assert-TestId $built)) { Stop-Run "the APK id is $built, not $pkg" }
  Write-Step "step 7: APK id $built ($buildType, $([int]((Get-Item $apk).Length / 1MB)) MB)" | Out-Host
  return $apk
}

# The APK's lib/arm64-v8a entries for the three native libs: a missing one
# fails the run, named.
function Assert-ApkLibs([string]$apk) {
  Add-Type -AssemblyName System.IO.Compression.FileSystem
  $zip = [System.IO.Compression.ZipFile]::OpenRead($apk)
  try {
    $entries = @{}
    foreach ($e in $zip.Entries) { $entries[$e.FullName] = $e.Length }
  } finally { $zip.Dispose() }
  $gone = @()
  foreach ($l in $kNativeLibs) {
    $name = "lib/arm64-v8a/$l"
    if ($entries.ContainsKey($name)) { Write-Step "step 7: APK holds $name ($($entries[$name]) bytes)" | Out-Host } else { $gone += $name }
  }
  if ($gone.Count -gt 0) { Stop-Run "the APK lacks $($gone -join ', ')" }
}

$wallet = Split-Path -Parent $PSScriptRoot
$pkg = "$kProductionId$Suffix"
$buildType = if ($DebugBuild) { 'debug' } else { 'profile' }
$rc = 1
$runDir = $null
$tunnel = $null
$reversed = @()
$refreshSaved = @()
$peakPssKb = 0
$t0 = Get-Date
$startFree = 0
$minFree = 0
try {
  # ---- 1. Arguments and the test id.
  Write-Step "step 1: arguments (alias $Alias, mode $Mode, build $buildType, test id suffix $Suffix)"
  if ($argFault) { Stop-Run $argFault }
  if (-not (Assert-TestId $pkg)) { Stop-Run "the test id $pkg must be $kProductionId plus a suffix such as .moneyflowtest" }
  Write-Step "step 1: test id $pkg (not the production id)"
  if (-not (Test-MoneyFlowAlias $Alias)) { Stop-Run 'the alias must be an ssh config host name, not an address' }
  if ($Mode -ne 'own-node' -and $Mode -ne 'bare') { Stop-Run '-Mode is own-node or bare' }
  if ($DryRun -and $BuildOnly) { Stop-Run 'pass -DryRun or -BuildOnly, not both' }
  if ($BuildOnly -and $RefreshHz -ne 0) { Stop-Run '-BuildOnly never touches the phone: drop -RefreshHz' }
  if ($DryRun -or $BuildOnly) {
    if ($RemoteRpcPort -le 0) { $RemoteRpcPort = 1; Write-Step 'step 1: -RemoteRpcPort not given (dry-run placeholder)' }
    if (-not $RemoteSeedPath) { $RemoteSeedPath = 'run-dir/alice.seed'; Write-Step 'step 1: -RemoteSeedPath not given (dry-run placeholder)' }
    if (-not $Bob) { $Bob = 'ssa1dryrun'; Write-Step 'step 1: -Bob not given (dry-run placeholder)' }
    if ($Mode -eq 'bare' -and -not $CheckpointB64) { Write-Step 'step 1: -CheckpointB64 not given (bare mode needs it; a real run stops here)' }
  } elseif ($Mode -eq 'bare' -and -not $CheckpointB64) {
    Stop-Run '-Mode bare needs -CheckpointB64 (the fixture''s checkpointB64)'
  }
  if ($CheckpointB64 -and $CheckpointB64 -notmatch '^[A-Za-z0-9+/=]+$') { Stop-Run '-CheckpointB64 is base64' }
  if ($RemoteRpcPort -le 0 -or $RemoteRpcPort -gt 65535) { Stop-Run '-RemoteRpcPort (the fixture''s "rpc" proxy port) is required' }
  if (-not $RemoteSeedPath) { Stop-Run '-RemoteSeedPath (the fixture''s seed file on the pool) is required' }
  if (-not $Bob.StartsWith('ssa1')) { Stop-Run '-Bob must be the fixture''s ssa1 bobDest' }
  if ($AliceSpendable -and $AliceSpendable -notmatch '^\d+$') { Stop-Run '-AliceSpendable is integer units' }
  if ($RefreshHz -ne 0 -and ($RefreshHz -lt 30 -or $RefreshHz -gt 240)) { Stop-Run '-RefreshHz is a display rate such as 60' }

  # ---- 2. Tools and memory.
  Write-Step 'step 2: tools'
  if ($BuildOnly) {
    if (-not (Get-Command $Flutter -ErrorAction SilentlyContinue)) { Stop-Run "$Flutter is not on PATH" }
    Write-Step "step 2: $Flutter found (build only: adb, ssh and scp not used)"
  } elseif (-not $Adb) {
    $onPath = Get-Command adb -ErrorAction SilentlyContinue
    $sdk = if ($env:ANDROID_HOME) { $env:ANDROID_HOME } else { Join-Path $env:LOCALAPPDATA 'Android\Sdk' }
    $inSdk = Join-Path $sdk 'platform-tools\adb.exe'
    $Adb = if ($onPath) { $onPath.Source } elseif (Test-Path $inSdk) { $inSdk } else { '' }
  }
  if (-not $BuildOnly) {
    if (-not $Adb) { Stop-Run 'adb not found (on PATH or in the Android SDK platform-tools)' }
    Write-Step 'step 2: adb found'
    foreach ($tool in @($Flutter, 'ssh', 'scp')) {
      if (-not (Get-Command $tool -ErrorAction SilentlyContinue)) { Stop-Run "$tool is not on PATH" }
      Write-Step "step 2: $tool found"
    }
  }
  $startFree = Get-FreeMB
  $minFree = $startFree
  Write-Step "step 2: free memory $startFree MB (floor $MinFreeMB MB)"
  if ($startFree -lt $MinFreeMB) { Stop-Run "free memory $startFree MB is below $MinFreeMB MB" }

  # ---- 3. Native libs (presence).
  $jni = Join-Path $wallet 'android\app\src\main\jniLibs\arm64-v8a'
  $missing = @()
  foreach ($l in @('libshear_admit.so', 'libsodium.so', 'libshear_v3.so')) {
    if (Test-Path (Join-Path $jni $l)) { Write-Step "step 3: $l present" } else { $missing += $l; Write-Step "step 3: $l MISSING in jniLibs\arm64-v8a" }
  }
  if ($missing.Count -gt 0) {
    $why = "arm64 native libs missing: $($missing -join ', ') (build them with green24 on the pool, then copy them into jniLibs\arm64-v8a)"
    if ($DryRun) { Write-Step "step 3: $why; a real run stops here" } else { Stop-Run $why }
  }
  if ($DryRun) {
    Write-Step "step 7 (not run): gradlew app:assemble$((Get-Culture).TextInfo.ToTitleCase($buildType)) -Ptarget=integration_test/money_flow_gui_test.dart -PshearIdSuffix=$Suffix -Pdart-defines=<base64 list> -x buildShearAdmitSo -x buildLibsodiumSo -x buildShearV3So"
    Write-Step "step 9 (not run): $Flutter drive $(if ($DebugBuild) { '' } else { '--profile ' })--use-application-binary build\app\outputs\flutter-apk\app-$buildType.apk --driver=test_driver/integration_test.dart --target=integration_test/money_flow_gui_test.dart -d <serial>"
    if ($RefreshHz -gt 0) {
      foreach ($k in (Get-RefreshKeys $RefreshHz)) {
        Write-Step "step 6 (not run): read    adb -s <serial> shell settings get $($k[0]) $($k[1])"
        Write-Step "step 6 (not run): set     adb -s <serial> shell settings put $($k[0]) $($k[1]) $($k[2])"
        Write-Step "step 6 (not run): restore adb -s <serial> shell settings put $($k[0]) $($k[1]) <value read>   (or: settings delete $($k[0]) $($k[1]) when it read null)"
      }
    }
  }

  # ---- Build only: step 7 with placeholder ports and dest; no adb, no host.
  if ($BuildOnly) {
    $plain = @(
      'MONEY_FLOW_RPC=http://127.0.0.1:1', 'MONEY_FLOW_PROBE=http://127.0.0.1:1',
      "MONEY_FLOW_SEED_FILE=/data/user/0/$pkg/files/money-flow-seed", 'MONEY_FLOW_SEED_DELETE=yes',
      "MONEY_FLOW_BOB=$Bob", "MONEY_FLOW_MODE=$Mode", "MONEY_FLOW_SEND_SHE=$SendShe"
    )
    if ($CheckpointB64) { $plain += "MONEY_FLOW_CHECKPOINT_B64=$CheckpointB64" }
    $tb = Get-Date
    $apk = Build-TestApk $plain
    Assert-ApkLibs $apk
    Write-Step "BUILD ONLY: $buildType APK built in $([int]((Get-Date) - $tb).TotalSeconds) s; laptop free memory low point $minFree MB; nothing installed, no adb call, no host contacted"
    $rc = 0
    exit 0
  }

  # ---- 4. The phone.
  Write-Step 'step 4: adb devices'
  $listed = Invoke-Adb @('devices') | Select-Object -Skip 1 | Where-Object { $_ -match '^\S+\s+\S+' }
  if ($LASTEXITCODE -eq 124) { Stop-Run 'adb devices gave no answer: the adb server is wedged (adb kill-server, then unplug and replug the phone)' }
  $ready = @($listed | Where-Object { $_ -match '^\S+\s+device$' } | ForEach-Object { ($_ -split '\s+')[0] })
  $other = @($listed | Where-Object { $_ -notmatch '^\S+\s+device$' })
  Write-Step "step 4: $($ready.Count) authorized device(s), $($other.Count) other"
  if ($Serial) { $ready = @($ready | Where-Object { $_ -eq $Serial }) }
  if ($ready.Count -eq 0) {
    Write-Output 'NO DEVICE: plug the phone in and allow USB debugging'
    $rc = 4
    exit 4
  }
  if ($ready.Count -gt 1) { Stop-Run 'more than one device attached: pass -Serial' }
  $Serial = $ready[0]
  if ($DryRun) {
    Write-Step 'DRY RUN: a phone is attached; stopping before any build, install or host contact'
    $rc = 0
    exit 0
  }
  $before = Get-Packages
  if ($before -contains $pkg) { Stop-Run "$pkg is already on the phone and was not installed by this run" }
  Write-Step 'step 4: the test id is not on the phone'

  # ---- 5. Tunnel, adb reverse, and the phone reaches the node.
  $runDir = Join-Path ([System.IO.Path]::GetTempPath()) ("money-flow-android-" + [guid]::NewGuid().ToString('N').Substring(0, 12))
  New-Item -ItemType Directory -Path $runDir | Out-Null
  $logDir = Join-Path $wallet 'build\money-flow-android'
  New-Item -ItemType Directory -Force -Path $logDir | Out-Null
  # The device-side ports are compiled into the APK and mapped to the
  # tunnel's local ports by adb reverse.
  $devicePort = Get-MoneyFlowFreePort
  $deviceProbe = if ($RemoteProbePort -gt 0) { Get-MoneyFlowFreePort } else { 0 }
  $tunnel = Open-MoneyFlowTunnel -Alias $Alias -RemotePort $RemoteRpcPort -RemoteProbePort $RemoteProbePort -ErrLog (Join-Path $runDir 'ssh.err')
  Write-Step 'step 5: tunnel up'
  # Counted as added before the call, so a reverse whose answer was lost is
  # still removed in finally (removing one that was never set is harmless).
  $reversed += "tcp:$devicePort"
  Invoke-Adb @('-s', $Serial, 'reverse', "tcp:$devicePort", "tcp:$($tunnel.LocalPort)") | Out-Null
  if ($LASTEXITCODE -ne 0) { Stop-Run 'adb reverse failed' }
  if ($deviceProbe) {
    $reversed += "tcp:$deviceProbe"
    Invoke-Adb @('-s', $Serial, 'reverse', "tcp:$deviceProbe", "tcp:$($tunnel.LocalProbePort)") | Out-Null
    if ($LASTEXITCODE -ne 0) { Stop-Run 'adb reverse (probe) failed' }
  }
  Write-Step 'step 5: adb reverse set'
  # curl on the phone (not nc: toybox nc printed nothing in the owner's
  # check). The probe port keeps this out of the fixture's request record.
  $checkPort = if ($deviceProbe) { $deviceProbe } else { $devicePort }
  $code = ((Invoke-Adb @('-s', $Serial, 'shell', "curl -s -m 10 -o /dev/null -w '%{http_code}' http://127.0.0.1:$checkPort/stats")) -join '').Trim()
  if ($code -ne '200') { Stop-Run "preflight: curl on the phone got '$code' from the reversed port (want 200): tunnel, adb reverse or fixture down" }
  Write-Step 'step 5: preflight: the phone reaches the node through adb reverse and the tunnel (HTTP 200)'

  # ---- 6. Refresh rate.
  if ($RefreshHz -gt 0) {
    foreach ($k in (Get-RefreshKeys $RefreshHz)) {
      $was = Read-Setting $k[0] $k[1]
      # Never force a setting whose old value is unknown: it could not be put back.
      if ($was -eq '<no answer>') { Stop-Run "the phone did not answer a read of $($k[0]) $($k[1]); nothing forced past this point" }
      $refreshSaved += , @($k[0], $k[1], $was)
      Invoke-Adb @('-s', $Serial, 'shell', 'settings', 'put', $k[0], $k[1], $k[2]) | Out-Null
      $now = Read-Setting $k[0] $k[1]
      Write-Step "step 6: $($k[0]) $($k[1]): before '$was', after '$now'"
    }
  }

  # ---- 7. The APK under the test id.
  $seedOnDevice = "/data/user/0/$pkg/files/money-flow-seed"
  $plain = @(
    "MONEY_FLOW_RPC=http://127.0.0.1:$devicePort",
    "MONEY_FLOW_PROBE=http://127.0.0.1:$(if ($deviceProbe) { $deviceProbe } else { $devicePort })",
    "MONEY_FLOW_SEED_FILE=$seedOnDevice",
    'MONEY_FLOW_SEED_DELETE=yes',
    "MONEY_FLOW_BOB=$Bob",
    "MONEY_FLOW_MODE=$Mode",
    "MONEY_FLOW_SEND_SHE=$SendShe"
  )
  if ($AliceSpendable) { $plain += "MONEY_FLOW_ALICE_SPENDABLE=$AliceSpendable" }
  if ($CheckpointB64) { $plain += "MONEY_FLOW_CHECKPOINT_B64=$CheckpointB64" }
  if ($RefreshHz -gt 0) { $plain += "MONEY_FLOW_EXPECT_HZ=$RefreshHz" }
  $apk = Build-TestApk $plain
  Assert-ApkLibs $apk

  # ---- 8. Seed into the run temp folder.
  $seedCopy = Join-Path $runDir 'alice.seed'
  # r46b FUX46b-1: each line as plain text (Out-String kept PS 5.1's error view).
  $scpSaid = @(Invoke-Native { & scp -q -o BatchMode=yes "${Alias}:$RemoteSeedPath" $seedCopy 2>&1 } | ForEach-Object { "$_" }) -join ' '
  if ($LASTEXITCODE -ne 0 -or -not (Test-Path $seedCopy)) {
    Stop-Run "scp of the seed file failed ($(Hide-HostAddress $scpSaid.Trim()))"
  }
  $seedHex = (Get-Content -Raw $seedCopy).Trim()
  if ($seedHex -notmatch '^[0-9a-f]{64}$') { Stop-Run 'the seed file does not hold a 32-byte hex seed' }
  Write-Step 'step 8: seed copied into the run temp folder'

  # ---- 9. flutter drive; the seed is written into the test app once installed.
  $driveLog = Join-Path $logDir 'drive.log'
  $script:seedPushed = $false
  $onTick = {
    if (-not $script:seedPushed) {
      if ((Get-Packages) -contains $pkg) {
        Invoke-Adb @('-s', $Serial, 'shell', "run-as $pkg sh -c 'mkdir -p files && cat > files/money-flow-seed'") 30 $seedCopy | Out-Null
        if ($LASTEXITCODE -eq 0) { $script:seedPushed = $true; Write-Step 'step 9: seed written into the test app files (run-as, stdin)' }
      }
    }
    $pss = Get-TestAppPssKb
    if ($pss -gt $script:peakPssKb) { $script:peakPssKb = $pss }
  }
  Write-Step "step 9: flutter drive ($buildType)"
  # --no-pub: step 7 resolved against the lock; drive must not rewrite it.
  $driveArgs = @('drive', '--no-pub')
  if (-not $DebugBuild) { $driveArgs += '--profile' }
  $driveArgs += @('--use-application-binary', $apk, '--driver=test_driver/integration_test.dart',
    '--target=integration_test/money_flow_gui_test.dart', '-d', $Serial)
  # The tunnel is the phone's only way to the node (adb reverse ends in it).
  # A drop (the laptop's link resets now and then) is restored on the same
  # local ports and said, with ssh's reason and the time out of reach; the
  # app sees a short outage and its checks judge how it copes. A tunnel that
  # cannot be restored in 30 s stops the run (the Windows leg, 6 Dec, went
  # on 27 min without one).
  $script:tunnelDrops = 0
  $tunnelGone = {
    $lost = Get-MoneyFlowTunnelLost $tunnel
    if ($lost) {
      $down = Get-Date
      $script:tunnelDrops++
      if (Restore-MoneyFlowTunnel $tunnel) {
        Write-Step "TUNNEL DROP $($script:tunnelDrops) ($lost); restored on the same ports, node out of reach about $([math]::Round(((Get-Date) - $down).TotalSeconds + 2.5, 1)) s" | Out-Host
      } else {
        "the tunnel exited ($lost) and could not be restored in 30 s ($(Get-MoneyFlowTunnelLost $tunnel))"
      }
    }
  }
  $rc = Invoke-Watched (Get-Command $Flutter).Source $driveArgs $wallet $driveLog $onTick $DriveLimitMin $tunnelGone
  Write-Step "tunnel drops during the run: $($script:tunnelDrops)$(if ($rc -eq 4) { ' (the last one not restored)' } elseif ($script:tunnelDrops) { ' (each restored; see TUNNEL DROP lines)' })"
  if (-not $script:seedPushed) { Write-Step 'step 9: the seed was never written (the app was not seen installed, or run-as refused: is the APK debuggable?)' }
  $driveLines = @(Get-Content $driveLog -ErrorAction SilentlyContinue) + @(Get-Content "$driveLog.err" -ErrorAction SilentlyContinue)
  $driveLines |
    Select-String -Pattern 'MONEY_FLOW|EXPECTED-RED|PENDING |FRAME GATE|All tests passed|Some tests failed|^(flutter: )?(flow |login |sync |follow |light-follow |send |receive |vault-)' |
    ForEach-Object { Hide-HostAddress $_.Line }
  Get-NoSummaryTail $driveLines
  Write-Output (Hide-HostAddress "MONEY_FLOW_MEM {`"platform`":`"android`",`"peakMB`":$([int]($peakPssKb / 1024)),`"source`":`"dumpsys meminfo TOTAL PSS of $pkg, polled every 5 s`"}")
} catch {
  $rc = 2
  Write-Output (Hide-HostAddress "MONEY_FLOW_ANDROID REFUSED: $($_.Exception.Message)")
} finally {
  # Leave nothing behind but what was there.
  $notRestored = @()
  foreach ($s in $refreshSaved) {
    if ($s[2] -eq 'null' -or $s[2] -eq '') {
      Invoke-Adb @('-s', $Serial, 'shell', 'settings', 'delete', $s[0], $s[1]) | Out-Null
    } else {
      Invoke-Adb @('-s', $Serial, 'shell', 'settings', 'put', $s[0], $s[1], $s[2]) | Out-Null
    }
    $back = Read-Setting $s[0] $s[1]
    $same = ($back -eq $s[2]) -or (($s[2] -eq 'null' -or $s[2] -eq '') -and $back -eq 'null')
    if (-not $same) { $notRestored += "$($s[0]) $($s[1]) (now '$back', was '$($s[2])')" }
    Write-Step "refresh restored: $($s[0]) $($s[1]) now '$back' (was '$($s[2])')$(if (-not $same) { ' NOT RESTORED' })"
  }
  if ($notRestored.Count) { Write-Step "RESTORE INCOMPLETE on the phone: $($notRestored -join '; ')" }
  foreach ($r in $reversed) { Invoke-Adb @('-s', $Serial, 'reverse', '--remove', $r) | Out-Null }
  if ($reversed.Count) { Write-Step 'adb reverse removed' }
  if ($Serial -and -not $DryRun -and -not $BuildOnly -and $Adb) {
    $left = @(Get-Packages)
    if ($left -contains $pkg) {
      if (Assert-TestId $pkg) {
        Invoke-Adb @('-s', $Serial, 'uninstall', $pkg) 90 | Out-Null
      } else {
        Write-Step "REFUSED to uninstall ${pkg}: not the suffixed test id"
      }
    }
    $final = @(Get-Packages)
    Write-Step "test app left on phone: $(if ($final -contains $pkg) { 'yes' } else { 'no' })"
  }
  if ($tunnel) { Close-MoneyFlowTunnel $tunnel; Write-Step 'tunnel stopped' }
  if ($runDir -and (Test-Path $runDir)) { Remove-Item -Recurse -Force $runDir -ErrorAction SilentlyContinue }
  if ($startFree -gt 0 -and -not $DryRun) {
    Write-Step "run time $([int]((Get-Date) - $t0).TotalSeconds) s; laptop peak memory used $($startFree - $minFree) MB"
  }
  if ($DryRun -or $BuildOnly) { Write-Output "PENDING android-leg: has not run green on the owner's phone" }
  if ($script:adbTimeouts -gt 0) { Write-Step "ADB: $($script:adbTimeouts) call(s) got no answer and were stopped; check the phone by hand (test app, refresh settings, adb reverse --list)" }
  Write-Step "RC $rc"
}
exit $rc
