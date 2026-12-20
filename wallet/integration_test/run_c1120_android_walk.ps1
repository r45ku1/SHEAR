# Runs the combined-1120 platform walk (c1120_platform_walk_test.dart) on one
# Android phone with flutter drive. Windows PowerShell 5.1. Run from the repo
# root of a dedicated worktree (it checks out the fetched head there).
#
# Safety: the app is always installed under a test id (com.shear.shear_wallet
# plus -Suffix, never the bare production id). Before installing it, the
# script refuses when any installed or kept-data package already has that id.
# flutter drive uninstalls the test app at the end; if it is still there, the
# script uninstalls that one id and nothing else. Logcat is not read.
#
# Native libs: the arm64 libshear_admit.so, libsodium.so and libshear_v3.so
# are copied from -LibsFrom (an scp source directory) and their sha256 checked
# against the source host; the Gradle steps that would cross-compile them are
# skipped (-x), since they need bash, Rust and the NDK.
#
# Options, each "-Name value" (or -Name:value): -Serial, -ShotDir, -Fetch,
# -Branch, -LibsFrom, -Suffix, -Flutter, -Adb; the defaults are in the table
# below. -Serial and -ShotDir are required; the script checks them itself, so
# a missing one is a REFUSED line and not PowerShell's own error.
# r46f (PA46f-3, CA46f-2): this script declares no parameters. A declared one
# given no value ("-Serial" as the last word) was refused by PowerShell before
# the first statement, in its own error view, with this script's full path.
# The options are read from $args by Read-RunnerOptions (run_host_filter.ps1)
# after the trap is set: names as before, whole words only (no short forms),
# and nothing is positional.
$ErrorActionPreference = 'Stop'
# r46e (CA P3-1, PA46e-2, PSA46e-H1, FUX46e P3-2): an error nothing handled
# ended the run with PowerShell's own error view: the message (a cmdlet names
# the path it could not find) and "At <full script path>:<line>", past the
# filter. The filter is loaded first, before any other statement; if it does
# not load, the run stops with fixed words. From there on the trap below ends
# the run on any unhandled error with one REFUSED line, the message through
# Hide-HostAddress and no position text, and exit code 2 as Stop-Walk does.
# Hide-HostAddress and Get-NoSummaryTail: every ssh, scp and drive-log line
# this runner prints goes through them (round 46, FUX P3-3).
try { . (Join-Path $PSScriptRoot 'run_host_filter.ps1') } catch { Write-Output 'C1120_ANDROID REFUSED: run_host_filter.ps1 did not load'; exit 2 }
trap { Write-Output (Hide-HostAddress "C1120_ANDROID REFUSED: $($_.Exception.Message)"); exit 2 }
$opt = Read-RunnerOptions $args ([ordered]@{
  Serial = ''
  ShotDir = ''
  Fetch = ''
  Branch = 'grok/combined-1120'
  LibsFrom = ''
  Suffix = '.c1120test'
  Flutter = 'flutter'
  Adb = 'adb'
})
foreach ($n in @($opt.Keys)) { Set-Variable -Name $n -Value $opt[$n] }

# U11: Windows PowerShell 5.1 turns each stderr line of a native command into
# an ErrorRecord (NativeCommandError); with $ErrorActionPreference = 'Stop'
# the first one (flutter drive's "VMServiceFlutterDriver: Connecting ...", a
# Gradle SDK XML warning, git or ssh progress) terminates the script, even
# when the stream is redirected, before its summary, RC line and uninstall.
# 'Stop' stays for cmdlets; every native call runs through Invoke-Native,
# which lowers it to 'Continue' for that call only. $LASTEXITCODE still
# carries the call's exit code, and each one is checked as before.
# r46e: with 'Continue', a native command's stderr that is not redirected
# goes straight to the console, past the filter (git names a lock file by its
# full path, adb names a TCP serial by address). Every call below sends it
# somewhere: 2>&1 into text that is printed through the filter, 2>$null, or
# *> a file or $null.
function Invoke-Native([scriptblock]$Call) {
  $saved = $ErrorActionPreference
  $ErrorActionPreference = 'Continue'
  try { & $Call } finally { $ErrorActionPreference = $saved }
}

# r46d (PA46d-3, PSA46d-H2, FUX46d P3-2): every line this runner prints that
# carries a value (a parameter such as -ShotDir or -Serial, a tool's answer)
# goes through Hide-HostAddress whole, here and at each Write-Output below; a
# line of fixed words needs no filter.
function Stop-Walk([string]$why) { Write-Output "C1120_ANDROID REFUSED: $(Hide-HostAddress $why)"; exit 2 }

if ($argFault) { Stop-Walk $argFault }
if ([string]::IsNullOrWhiteSpace($Serial)) { Stop-Walk '-Serial (the phone, as adb devices lists it) is required' }
if ([string]::IsNullOrWhiteSpace($ShotDir)) { Stop-Walk '-ShotDir (the screenshot folder) is required' }
if ([string]::IsNullOrWhiteSpace($Suffix) -or -not $Suffix.StartsWith('.')) { Stop-Walk 'a test id suffix such as .c1120test is required' }
$pkg = "com.shear.shear_wallet$Suffix"
if (-not (Test-Path 'wallet\integration_test\c1120_platform_walk_test.dart')) { Stop-Walk 'run from the repo root' }

# 1. The head to test.
if ($Fetch) {
  Invoke-Native { git checkout -q -- wallet/pubspec.lock wallet/linux/flutter wallet/macos/Flutter wallet/windows/flutter 2>$null }
  # r46b FUX46b-2: an ssh remote's errors name the host by address; git's
  # words are kept and printed only with addresses hidden.
  $fetchSaid = @(Invoke-Native { git fetch -q $Fetch $Branch 2>&1 } | ForEach-Object { "$_" }) -join ' '
  if ($LASTEXITCODE -ne 0) { Stop-Walk "fetch of $Branch failed$(if ($fetchSaid.Trim()) { ' (' + (Hide-HostAddress $fetchSaid.Trim()) + ')' })" }
  $checkoutSaid = @(Invoke-Native { git checkout -q --detach FETCH_HEAD 2>&1 } | ForEach-Object { "$_" }) -join ' '
  if ($LASTEXITCODE -ne 0) { Stop-Walk "checkout of the fetched head failed (local changes?)$(if ($checkoutSaid.Trim()) { ' (' + $checkoutSaid.Trim() + ')' })" }
}
$head = "$(Invoke-Native { git rev-parse HEAD 2>$null })".Trim()
if ($LASTEXITCODE -ne 0 -or -not $head) { Stop-Walk 'git rev-parse HEAD failed (not a git checkout?)' }
Write-Output (Hide-HostAddress "C1120_ANDROID HEAD $head")

# 2. Native libs.
$jni = 'wallet\android\app\src\main\jniLibs\arm64-v8a'
New-Item -ItemType Directory -Force $jni | Out-Null
$libs = @('libshear_admit.so', 'libsodium.so', 'libshear_v3.so')
if ($LibsFrom) {
  $hostPart, $dirPart = $LibsFrom.Split(':', 2)
  foreach ($l in $libs + @('libshear_admit.so.sha256', 'libsodium.so.sha256')) {
    # Round 46 (FUX P3-3): scp names the host by address when it fails; its
    # words are kept and printed only with addresses hidden.
    # r46b FUX46b-1: each line as plain text (Out-String kept PS 5.1's error view).
    $scpSaid = @(Invoke-Native { scp -q "${LibsFrom}/$l" "$jni\$l" 2>&1 } | ForEach-Object { "$_" }) -join ' '
    if ($LASTEXITCODE -ne 0) { Stop-Walk "copy of $l failed ($(Hide-HostAddress $scpSaid.Trim()))" }
  }
  $remote = @(Invoke-Native { ssh $hostPart "cd '$dirPart' && sha256sum $($libs -join ' ')" 2>&1 } | ForEach-Object { "$_" })
  $sshRc = $LASTEXITCODE
  foreach ($l in $libs) {
    $want = ($remote | Where-Object { $_ -match "^[0-9a-f]{64} \*?$([regex]::Escape($l))$" } | ForEach-Object { ($_ -split '\s+')[0] })
    $got = (Get-FileHash "$jni\$l" -Algorithm SHA256).Hash.ToLower()
    if ($want -ne $got) {
      $said = ($remote | Where-Object { $_ -notmatch '^[0-9a-f]{64} ' }) -join ' '
      Stop-Walk "sha256 of $l does not match the source (ssh rc $sshRc$(if ($said) { ': ' + (Hide-HostAddress $said.Trim()) }))"
    }
    Write-Output (Hide-HostAddress "C1120_ANDROID lib $l sha256 $got")
  }
}
foreach ($l in $libs) { if (-not (Test-Path "$jni\$l")) { Stop-Walk "$l missing in jniLibs" } }

# 3. Debug APK with the walk as its target, under the test id.
Push-Location wallet
Invoke-Native { & $Flutter pub get *> $null }
# The gradle wrapper is git-ignored (android/.gitignore): Flutter writes it on
# a tree's first Android build, so a fresh checkout has none.
if (-not (Test-Path 'android\gradlew.bat')) {
  Invoke-Native { & $Flutter build apk --config-only --no-pub *> $null }
  if ($LASTEXITCODE -ne 0 -or -not (Test-Path 'android\gradlew.bat')) { Pop-Location; Stop-Walk "no gradle wrapper (android\gradlew.bat), and flutter build apk --config-only did not write it (rc $LASTEXITCODE)" }
  Write-Output 'C1120_ANDROID gradle wrapper written by flutter build apk --config-only'
}
Push-Location android
Invoke-Native { & .\gradlew.bat app:assembleDebug "-Ptarget=integration_test/c1120_platform_walk_test.dart" "-PshearIdSuffix=$Suffix" -x buildShearAdmitSo -x buildLibsodiumSo -x buildShearV3So --console=plain *> ..\build\c1120-gradle.log }
$gradleRc = $LASTEXITCODE
Pop-Location
if ($gradleRc -ne 0) { Pop-Location; Stop-Walk 'gradle build failed (wallet\build\c1120-gradle.log)' }
$apk = 'build\app\outputs\flutter-apk\app-debug.apk'
$sdk = if ($env:ANDROID_HOME) { $env:ANDROID_HOME } else { "$env:LOCALAPPDATA\Android\Sdk" }
# r46e: an SDK with no build-tools folder is this runner's own refusal (the
# lookup used to throw, naming the folder by its full path).
$aapt = Get-ChildItem "$sdk\build-tools" -Recurse -Filter aapt2.exe -ErrorAction SilentlyContinue | Sort-Object FullName | Select-Object -Last 1
if (-not $aapt) { Pop-Location; Stop-Walk 'aapt2 not found in the Android SDK build-tools (set ANDROID_HOME)' }
$built = "$(Invoke-Native { & $aapt.FullName dump packagename $apk 2>$null })".Trim()
if ($built -ne $pkg) { Pop-Location; Stop-Walk "the APK id is $built, not $pkg" }

# 4. The phone: attached, and no package already holds the test id.
$state = (Invoke-Native { & $Adb devices 2>$null }) | Where-Object { $_ -match "^$Serial\s+(\S+)" } | ForEach-Object { $Matches[1] }
if ($state -ne 'device') { Pop-Location; Stop-Walk "$Serial is not attached and authorized ($state)" }
$before = (Invoke-Native { & $Adb -s $Serial shell pm list packages -u com.shear 2>$null }) -replace '^package:', ''
if ($before -contains $pkg) { Pop-Location; Stop-Walk "$pkg is already on the phone and was not installed by this run" }

# 5. The walk.
New-Item -ItemType Directory -Force $ShotDir | Out-Null
$log = Join-Path $ShotDir 'drive.log'
$env:C1120_SHOT_DIR = $ShotDir
Invoke-Native { & $Flutter drive --use-application-binary $apk --driver=test_driver/integration_test.dart --target=integration_test/c1120_platform_walk_test.dart -d $Serial *> $log }
$rc = $LASTEXITCODE
Pop-Location

# 6. Leave nothing behind but what was there.
$after = (Invoke-Native { & $Adb -s $Serial shell pm list packages -u com.shear 2>$null }) -replace '^package:', ''
if ($after -contains $pkg) { Invoke-Native { & $Adb -s $Serial uninstall $pkg *> $null } }
$final = (Invoke-Native { & $Adb -s $Serial shell pm list packages -u com.shear 2>$null }) -replace '^package:', ''
Write-Output (Hide-HostAddress "C1120_ANDROID test app left on phone: $(if ($final -contains $pkg) { 'yes' } else { 'no' })")

Get-Content $log | Select-String -Pattern 'C1120_WALK (FAIL|NOTE|SUMMARY)|All tests passed|Some tests failed' | ForEach-Object { Hide-HostAddress $_.Line }
Get-NoSummaryTail @(Get-Content $log -ErrorAction SilentlyContinue)
Write-Output (Hide-HostAddress "C1120_ANDROID screenshots $((Get-ChildItem $ShotDir -Filter *.png).Count) in $ShotDir")
Write-Output (Hide-HostAddress "C1120_ANDROID RC $rc")
exit $rc
