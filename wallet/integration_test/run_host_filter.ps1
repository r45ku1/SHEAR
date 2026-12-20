# What the device and desktop runners print from ssh, scp and the drive log,
# with host addresses hidden. Windows PowerShell 5.1. Dot-source it:
#   . (Join-Path $PSScriptRoot 'run_host_filter.ps1')
# One copy for every runner (round 46, FUX P3-3/P3-4): the walk runner printed
# scp and ssh errors unfiltered, and three copies of the filter had drifted
# apart in where they were used. tests/test_runner_host_filter.js applies these
# patterns to sample lines and checks every runner uses them.

# ssh and scp name the host by address ("Connection reset by <addr> port
# 22"). Every line a runner prints from them or from the drive log goes
# through here first, so a quoted run log carries no address.
# r46c FUX P3-3: and no machine path. A failed scp or git fetch names the
# operator's remote folder, a build error a local one. The folder of every
# absolute path (/a/b/, ~/a/, X:\a\) becomes <path>; the file name and the
# rest of the line stay. A wallet API route (/api/...) is not a path.
# r46d (PA46d-2, PSA46d-H1, FUX46d P3-4): the folder rules stopped at a space
# in a folder name, so the account name and every folder after it stayed, and
# they left a share path (\\server\share\...) and a file URL whole. The two
# path rules, both built from the same two pieces:
#   name char    [^\s/\\:*?"<>|]
#   folder name  a name char, then name chars or single spaces; a space that
#                comes before a new absolute path (" /a", " ~/a", " \\s") is
#                not part of the name, so two paths on one line stay two.
#   1. a drive (X:) or a share (\\server), then folders joined by backslashes
#      (one or more, so a JSON-escaped path counts): all of it, up to the last
#      backslash before a name, becomes <path>\
#   2. /a/b/, ~/a/, X:/a/ and file:///a/b/ (one folder or more, forward
#      slashes): becomes <path>/ ; a URL's host part and a route under /api/
#      are not paths, and neither is a repo-relative file (a/b.txt).
# Words after a path that are followed by a relative path are taken for
# folder names with spaces and hidden too: the filter errs on the hiding side.
# r46e (PA46e-3, PSA46e-H2):
#   - a path glued to a compiler flag (-I/a/b, -L/a/b, -IX:\a\b, /IX:\a\b in a
#     ninja or cl command line) was left whole, the letter before the slash
#     being a word character. The flag is kept ($1) and its path hidden; a
#     space before such a flag ends a folder name, as one before a path does.
#   - a path that ends in a separator (/a/b/, X:\a\b\) kept its last folder as
#     if it were a file name. The rules no longer ask for a name after the
#     last separator: the whole of it becomes <path>/ or <path>\.
#   - a share written with forward slashes (//server/share/x.git, as git for
#     Windows prints it) was left whole, server name included. Rule 2 takes
#     it; the two slashes of a URL (https://) come after a colon and are not
#     a share.
#   - a URL of any scheme but http, https and file (ssh://, git://, rsync://,
#     sftp://, git+ssh://) names a folder on the host: its scheme and host
#     part are kept ($1; an address in it is already <host>) and the folders
#     after it hidden, as for user@host:/a/b/c. An http(s) URL keeps its
#     route (a web route is not a machine folder, and /api/ lines must stay
#     readable); a file URL keeps "file://" in front of <path> as before. A
#     path with no leading slash (git@host:team/repo.git) is relative and
#     stays, as every relative path does.
# The patterns use only what .NET, JavaScript and Perl regexes share (the
# test reads them into JavaScript, run_host_filter.sh into Perl), with ' as
# \x27 so each stays one single-quoted string.
function Hide-HostAddress([string]$s) {
  $s = $s -replace '\b(host|by|from|to)\s+\S+(?=\s+port\b)', '$1 <host>'
  $s = $s -replace '\b\d{1,3}(\.\d{1,3}){3}\b', '<host>'
  $s = $s -replace '\b[0-9a-fA-F]{1,4}(:[0-9a-fA-F]{0,4}){2,7}\b', '<host>'
  $s = $s -replace '(?<![\w\\])(?:([-/][a-z]+)?[a-z]:|\\\\[^\s/\\:*?"<>|](?:[^\s/\\:*?"<>|]|[ ](?![ ]*[\x27"(]?(?:~?/|\\\\|-[a-z]+/)))*)(?:\\+[^\s/\\:*?"<>|](?:[^\s/\\:*?"<>|]|[ ](?![ ]*[\x27"(]?(?:~?/|\\\\|-[a-z]+/)))*)*\\+', '$1<path>\'
  $s = $s -replace '(?:(?<![\w.~/\\<>-])(-[a-z]+|(?!https?:|file:)[a-z][a-z0-9+.-]*://[^\s/\x27"]+)?(?:~|[a-z]:|(?<!:)/)?|(?<=\bfile://))/(?!api/)(?:[^\s/\\:*?"<>|](?:[^\s/\\:*?"<>|]|[ ](?![ ]*[\x27"(]?(?:~?/|\\\\|-[a-z]+/)))*/)+', '$1<path>/'
  return $s
}

# A drive that never reached a test summary (the build stopped, the app never
# started, the device went away) printed its reason only in the drive log, and
# the report, filtered to the runner's own and summary lines, said "RC 1" and
# nothing else (7 Dec: CMake stopped on a missing libsodium.dll). With no
# summary line, the report takes the log's last lines, host addresses hidden.
function Get-NoSummaryTail([string[]]$Lines, [int]$Count = 15) {
  $Lines = @($Lines | Where-Object { $null -ne $_ })
  if (@($Lines | Where-Object { $_ -match 'All tests passed|Some tests failed' }).Count) { return @() }
  $kept = @($Lines | Where-Object { $_.Trim() } | Select-Object -Last $Count)
  if (-not $kept.Count) { return @('drive log (no test summary): empty') }
  foreach ($l in $kept) { "drive log (no test summary): $(Hide-HostAddress $l)" }
}

# r46f (PA46f-3, CA46f-2, PSA46f-H1): a runner declares no parameters. A
# declared parameter given no value ("-Serial" as the last word, typed or
# not) is refused by PowerShell's binder before the script's first statement,
# in its own error view, which names the script by its full path (the account
# name with it); no trap or filter exists yet. So every runner reads its
# options from $args with this, after its filter is loaded and its trap is
# set, and refuses a fault through its own filtered REFUSED line.
#
#   $opt = Read-RunnerOptions $args ([ordered]@{ Serial = ''; MinFreeMB = 1536; DryRun = $false })
#
# $Spec names every option with its default; the default's type is the
# option's kind:
#   $false   a switch: -Name, -Name:$true, -Name:$false (also true, false, 1,
#            0, and the value as the next word after "-Name:", which is how
#            PowerShell hands over -Name:$false when no parameter is declared);
#   0        a whole number (up to 9 digits, a minus sign allowed);
#   4.0      a number (digits, at most one point);
#   ''       text, taken as given.
# An option that is not a switch takes the next word as its value, or the
# text after "-Name:". A next word that starts like an option ("-" and a
# letter) is not a value: the option then "needs a value". Names are whole
# words in any case (no short forms). Returned: a table with every option's
# value and argFault, the first fault in command-line order ('' when none):
#   unknown argument <word>   not "-Name" for a name in $Spec (a word with no
#                             name in front of it too: nothing is positional)
#   -Name is given twice
#   -Name needs a value
#   -Name is a switch         a switch given a value that is not true or false
#   -Name is a whole number   (the option is then 0, as before r46f)
#   -Name is a number
# It never throws and prints nothing: the runner refuses $opt.argFault.
function Read-RunnerOptions($Given, $Spec) {
  $o = @{ argFault = '' }
  foreach ($k in @($Spec.Keys)) { $o[$k] = $Spec[$k] }
  $list = @($Given)
  $seen = @{}
  for ($i = 0; $i -lt $list.Count; $i++) {
    $a = "$($list[$i])"
    $name = ''
    $fault = ''
    $colon = $false
    $v = ''
    if ($a -match '^-([A-Za-z][A-Za-z0-9]*)(:(.*))?$') {
      $word = $Matches[1]; $colon = [bool]$Matches[2]; $v = "$($Matches[3])"
      foreach ($k in @($Spec.Keys)) { if ($k -eq $word) { $name = $k } }
    }
    if (-not $name) {
      $fault = "unknown argument $a"
    } elseif ($seen.ContainsKey($name)) {
      $fault = "-$name is given twice"
    } else {
      $seen[$name] = $true
      $kind = $Spec[$name]
      $has = ($colon -and ($v -ne ''))
      if ($colon -and (-not $has) -and (($i + 1) -lt $list.Count)) { $i++; $v = "$($list[$i])"; $has = $true }
      if ((-not $colon) -and ($kind -isnot [bool]) -and (($i + 1) -lt $list.Count) -and ("$($list[$i + 1])" -notmatch '^-[A-Za-z]')) { $i++; $v = "$($list[$i])"; $has = $true }
      if ($kind -is [bool]) {
        if (-not $has) { if ($colon) { $fault = "-$name is a switch" } else { $o[$name] = $true } }
        elseif ($v -match '^\$?(true|1)$') { $o[$name] = $true }
        elseif ($v -match '^\$?(false|0)$') { $o[$name] = $false }
        else { $fault = "-$name is a switch" }
      } elseif (-not $has) {
        $fault = "-$name needs a value"
      } elseif ($kind -is [int]) {
        if ($v -match '^-?\d{1,9}$') { $o[$name] = [int]$v } else { $o[$name] = 0; $fault = "-$name is a whole number" }
      } elseif ($kind -is [double]) {
        if ($v -match '^-?(\d{1,6}(\.\d{1,6})?|\.\d{1,6})$') { $o[$name] = [double]$v } else { $o[$name] = 0.0; $fault = "-$name is a number" }
      } else {
        $o[$name] = $v
      }
    }
    if ($fault -and (-not $o['argFault'])) { $o['argFault'] = $fault }
  }
  return $o
}
