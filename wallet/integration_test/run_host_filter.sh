#!/usr/bin/env bash
# What the Linux runners print, with host addresses and machine paths hidden.
# Source it:  . "$(dirname "${BASH_SOURCE[0]}")/run_host_filter.sh"
#
# r46d (FUX46d P3-3): the Linux money-flow runner printed the whole flutter
# output as it came (a build error names a local folder, a step that threw
# names a file), and the Linux walk did the same. The Windows and Android
# runners filter every line through Hide-HostAddress (run_host_filter.ps1).
#
# hide_host_address is that same filter for a shell: it reads stdin line by
# line and applies the -replace rules of Hide-HostAddress, read out of
# run_host_filter.ps1 each time it starts (case-insensitive, every match, in
# order). There is one copy of the rules: this file holds no pattern of its
# own, so the two cannot drift apart. tests/test_runner_host_filter.js checks
# that the reader below reads every rule and that each runner prints through
# it. Needs perl (each runner checks for it before its first line).
#
# Use:  some command 2>&1 | hide_host_address
#       echo "a line with $value" | hide_host_address
# The function and the rules path are exported, so a `bash -c` child of a
# runner (the walk's D-Bus sessions) has them too.
RUN_HOST_FILTER_RULES="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/run_host_filter.ps1"
export RUN_HOST_FILTER_RULES

hide_host_address() {
  perl -e '
    use strict; use warnings;
    my $rules = shift @ARGV;
    open(my $fh, "<", $rules) or die "hide_host_address: the rules file cannot be read\n";
    my @steps; my $in = 0;
    while (my $l = <$fh>) {
      if ($l =~ /^function Hide-HostAddress\b/) { $in = 1; next; }
      next unless $in;
      last if $l =~ /^\}/;
      next if $l =~ /^\s*#/;
      while ($l =~ /-replace\s+\x27((?:[^\x27]|\x27\x27)*)\x27,\s*\x27((?:[^\x27]|\x27\x27)*)\x27/g) {
        my ($re, $to) = ($1, $2);
        s/\x27\x27/\x27/g for ($re, $to);
        push @steps, [qr/$re/i, $to];
      }
    }
    close($fh);
    die "hide_host_address: no rules read\n" unless @steps;
    $| = 1;
    while (my $line = <STDIN>) {
      for my $step (@steps) {
        my ($re, $to) = @$step;
        $line =~ s{$re}{ my $g1 = defined $1 ? $1 : ""; my $r = $to; $r =~ s/\$1/$g1/g; $r }ge;
      }
      print $line;
    }
  ' "$RUN_HOST_FILTER_RULES"
}
export -f hide_host_address

# r46e (PA46e-2, PSA46e-H1): a runner's stdout lines went through the filter,
# but what its commands and bash itself write to stderr did not: mkdir named
# the screenshot folder it could not make, and bash names the script by its
# full path when an argument is missing ("<folder>/run_x.sh: line 27: ...").
#
# hide_stderr: from the call on, everything this shell and its children write
# to stderr goes through hide_host_address first, then to the old stderr. A
# runner calls it once, right after it has checked that the filter runs.
# flush_hidden_stderr: at exit, closes this shell's stderr and waits (2 s at
# most) for the filter to write its last lines, so they are in the report
# before the runner is gone. Set it as, or call it from, the EXIT trap.
hide_stderr() {
  exec 2> >(hide_host_address >&2)
  RUN_HOST_FILTER_ERR_PID=${!:-}
}
flush_hidden_stderr() {
  [ -n "${RUN_HOST_FILTER_ERR_PID:-}" ] || return 0
  exec 2>&-
  local i
  for i in 1 2 3 4 5 6 7 8 9 10; do
    kill -0 "$RUN_HOST_FILTER_ERR_PID" 2>/dev/null || break
    sleep 0.2
  done
  RUN_HOST_FILTER_ERR_PID=''
}
