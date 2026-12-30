#!/bin/bash
# linux_round.sh <folder of the unpacked virtual screen> <bundle folder> <program> <pictures folder> <steps>
# The Linux test build in its real window on a virtual screen, in a file system view and a network of its own: nothing
# is installed on the machine, and the program reaches no net. Steps, split by ';': click=x,y  text=..  wait=s  shot=name  home  close
set -u
if [ "${INSIDE:-}" != 1 ]; then INSIDE=1 exec unshare -m -n "$0" "$@"; fi
X=$(readlink -f "$1"); B=$(readlink -f "$2"); P=$3; mkdir -p "$4"; S=$(readlink -f "$4")
mkdir -p "$X/tmp" "$B/test-data" && chmod 1777 "$X/tmp"
mount -t overlay overlay -o "lowerdir=$X/root/usr:/usr" /usr && mount --bind "$X/tmp" /tmp || exit 5
export HOME=$B/test-data XDG_CONFIG_HOME=$B/test-data XDG_DATA_HOME=$B/test-data XDG_CACHE_HOME=$B/test-data TMPDIR=$B/test-data
export DISPLAY=:97 LIBGL_ALWAYS_SOFTWARE=1 GDK_BACKEND=x11 NO_AT_BRIDGE=1; unset DBUS_SESSION_BUS_ADDRESS WAYLAND_DISPLAY
Xvfb :97 -screen 0 1280x720x24 -nolisten tcp >"$S/xvfb.txt" 2>&1 & x=$!
for i in $(seq 50); do xdotool getdisplaygeometry >/dev/null 2>&1 && break; sleep 0.2; done
"$B/$P" >"$S/program.txt" 2>&1 & p=$!
trap 'kill $p 2>/dev/null; kill $x 2>/dev/null' EXIT
r=$HOME/.shear/rounds.txt; lines() { [ -e "$r" ] && wc -l < "$r" || echo 0; }; n=$(lines)
for i in $(seq 300); do [ "$(lines)" -gt "$n" ] && break; kill -0 $p 2>/dev/null || { echo "the program ended"; tail -5 "$S/program.txt"; exit 6; }; sleep 0.1; done
IFS=';' read -ra steps <<< "$5"
for s in "${steps[@]}"; do k=${s%%=*}; a=${s#*=}
  case $k in
    click) xdotool mousemove "${a%,*}" "${a#*,}" sleep 0.05 click 1;;
    text) xdotool type --delay 25 "$a";;
    wait) sleep "$a";;
    shot) xwd -root -silent -out "$S/$a.xwd"; python3 -I "$(dirname "$0")/xwd_png.py" "$S/$a.xwd" "$S/$a.png" && rm "$S/$a.xwd";;
    home) t=$(date +%s%N); m=0 # until the white card of the home page stands there; the highest memory on the way
          for i in $(seq 600); do xwd -root -silent -out "$S/look.xwd"; h=$(python3 -I "$(dirname "$0")/xwd_png.py" "$S/look.xwd" 600 400); v=$(awk '/^VmRSS/{print $2}' /proc/$p/status); [ "${v:-0}" -gt $m ] && m=$v; [ "$h" = "255 255 255" ] && break; sleep 0.1; done
          rm -f "$S/look.xwd"; [ "$h" = "255 255 255" ] || { echo "no home page"; exit 10; }
          echo "home page after $((($(date +%s%N) - t) / 1000000)) ms, memory seen on the way $((m / 1024)) MB, high mark $(awk '/^VmHWM/{print int($2/1024)}' /proc/$p/status) MB";;
    close) t=$(date +%s%N); python3 -I "$(dirname "$0")/xclose.py" "$(xdotool search --onlyvisible --name TEST | head -1)" || exit 8
           for i in $(seq 200); do kill -0 $p 2>/dev/null || break; sleep 0.1; done; kill -0 $p 2>/dev/null && { echo "it did not close"; exit 9; }; wait $p; echo "closed after $((($(date +%s%N) - t) / 1000000)) ms, answer $?";;
  esac
  kill -0 $p 2>/dev/null || { [ "$k" = close ] || { echo "the program ended at $s"; tail -5 "$S/program.txt"; exit 7; }; }
done
tail -n +$((n + 1)) "$r"
