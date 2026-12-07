#!/bin/zsh
# Dry run of helper.sh as the normal user, with fake pmset, sudo, launchctl and ioreg (the lid).
# Nothing touches the real power settings, and the fake "pmset sleepnow" never sleeps the Mac.
set -u
ROOT=${0:A:h:h}
D=$ROOT/build/drytest
rm -rf "$D"; mkdir -p "$D"
cat > "$D/pmset" <<EOF
#!/bin/sh
case "\$1 \${2:-}" in
  "-g ") printf " SleepDisabled\t\t%s\n" "\$(cat $D/state)" ;;
  "-g batt") cat $D/batt ;;
  "-a disablesleep") echo "\$3" > $D/state; echo "disablesleep \$3" >> $D/calls ;;
  "sleepnow ") echo sleepnow >> $D/sleep_calls ;;
esac
EOF
cat > "$D/ioreg" <<EOF
#!/bin/sh
cat $D/lid
EOF
cat > "$D/sudo" <<EOF
#!/bin/sh
echo "sudo \$*" >> $D/sudo_calls
[ -e $D/sudo_refuses ] && exit 1
[ "\$1" = "-n" ] && shift
exec "\$@"
EOF
cat > "$D/launchctl" <<EOF
#!/bin/sh
echo "\$*" >> $D/lc_calls
EOF
chmod +x "$D/pmset" "$D/launchctl" "$D/sudo" "$D/ioreg"
sed -e "s#^PMSET=/usr/bin/pmset#PMSET=$D/pmset#" -e "s#^LAUNCHCTL=/bin/launchctl#LAUNCHCTL=$D/launchctl#" -e "s#^SUDO=/usr/bin/sudo#SUDO=$D/sudo#" \
    -e "s#^IOREG=/usr/sbin/ioreg#IOREG=$D/ioreg#" -e "s#^INTERVAL=3#INTERVAL=1#" \
  "$ROOT/helper.sh" > "$D/helper_test.sh"

AC=$'Now drawing from \'AC Power\'\n -InternalBattery-0 (id=1)\t15%; charging; 2:00 remaining present: true'
BAT50=$'Now drawing from \'Battery Power\'\n -InternalBattery-0 (id=1)\t50%; discharging; 5:00 remaining present: true'
BAT15=$'Now drawing from \'Battery Power\'\n -InternalBattery-0 (id=1)\t15%; discharging; 1:00 remaining present: true'
# What ioreg says about the lid. $1 = closing the lid sleeps this Mac (No with an outside display), $2 = lid is closed.
lid() { printf '+-o IOPMrootDomain  <class IOPMrootDomain>\n      "AppleClamshellCausesSleep" = %s\n      "AppleClamshellState" = %s\n' "$1" "$2"; }
LID_OPEN=$(lid Yes No); LID_SHUT=$(lid Yes Yes); LID_SHUT_ON_DISPLAY=$(lid No Yes)

pass=0; fail=0
check() { if [[ "$2" == "$3" ]]; then echo "PASS $1"; ((pass++)); else echo "FAIL $1: expected [$3] got [$2]"; ((fail++)); fi; }
REMOVED="remove local.lidawake.helper"

start() { # $1=batt text, $2=expiry, $3=lid text (default: open)
  echo 1 > "$D/state"; : > "$D/calls"; : > "$D/lc_calls"; : > "$D/sleep_calls"; rm -f "$D/req"; printf "%s\n" "$1" > "$D/batt"
  printf "%s\n" "${3:-$LID_OPEN}" > "$D/lid"
  /bin/sh "$D/helper_test.sh" "$D/req" "$2" 20 & HPID=$!
}
alive() { kill -0 $HPID 2>/dev/null && echo yes || echo no; }

# 1. Off-request file -> exactly one off call, removes its job, exits
start "$AC" 0; sleep 2; check "1a still running before request" "$(alive)" yes
touch "$D/req"; sleep 2
check "1b off-request -> one off call" "$(cat $D/calls)" "disablesleep 0"
check "1c removed its launchd job" "$(cat $D/lc_calls)" "$REMOVED"
check "1d helper exited" "$(alive)" no

# 2. Timer expiry
start "$AC" $(( $(date +%s) + 2 )); sleep 1; check "2a running before expiry" "$(alive)" yes
sleep 3
check "2b expiry -> one off call" "$(cat $D/calls)" "disablesleep 0"
check "2c removed its launchd job" "$(cat $D/lc_calls)" "$REMOVED"
check "2d helper exited" "$(alive)" no

# 3. On battery at 15% (limit 20) -> off
start "$BAT15" 0; sleep 2
check "3a low battery -> one off call" "$(cat $D/calls)" "disablesleep 0"
check "3b helper exited" "$(alive)" no

# 4. On charger at 15% -> no off
start "$AC" 0; sleep 3
check "4a 15% on charger -> no off call" "$(cat $D/calls)" ""
check "4b still running, job kept" "$(alive) $(cat $D/lc_calls)" "yes "
# 5. Sleep re-enabled elsewhere -> helper exits without calling pmset, still removes its job
echo 0 > "$D/state"; sleep 2
check "5a exits when already off" "$(alive)" no
check "5b no off call" "$(cat $D/calls)" ""
check "5c removed its launchd job" "$(cat $D/lc_calls)" "$REMOVED"

# 6. On battery at 50% -> keeps running
start "$BAT50" 0; sleep 3
check "6a 50% on battery -> no off call" "$(cat $D/calls)" ""
check "6b still running" "$(alive)" yes
kill $HPID 2>/dev/null; wait $HPID 2>/dev/null

# 7. Bad arguments fall back safely (expiry -> 0, battery -> 20)
echo 1 > "$D/state"; : > "$D/calls"; printf "%s\n" "$BAT15" > "$D/batt"
/bin/sh "$D/helper_test.sh" "$D/req" "abc" "x;rm" & HPID=$!; sleep 2
check "7 junk args -> defaults, low battery still triggers" "$(cat $D/calls)" "disablesleep 0"

kill $HPID 2>/dev/null; wait $HPID 2>/dev/null

# 8. Sudo mode: off goes through sudo -n with the exact allowed command line
startsudo() { echo 1 > "$D/state"; : > "$D/calls"; : > "$D/lc_calls"; : > "$D/sudo_calls"; : > "$D/sleep_calls"; rm -f "$D/req"
  printf "%s\n" "${1:-$LID_OPEN}" > "$D/lid"   # $1=lid text (default: open)
  printf "%s\n" "$AC" > "$D/batt"; /bin/sh "$D/helper_test.sh" "$D/req" 0 20 sudo & HPID=$!; }
rm -f "$D/sudo_refuses"; startsudo; sleep 1; touch "$D/req"; sleep 2
check "8a sudo mode: off via sudo with exact args" "$(cat $D/sudo_calls)" "sudo -n $D/pmset -a disablesleep 0"
check "8b sleep re-enabled" "$(cat $D/state)" 0
check "8c helper exited and removed its job" "$(alive) $(cat $D/lc_calls)" "no $REMOVED"

# 9. Sudo refused (rule removed): helper keeps retrying, never exits while lid sleep stays disabled
touch "$D/sudo_refuses"; startsudo; sleep 1; touch "$D/req"; sleep 3
check "9a still running while it cannot switch off" "$(alive)" yes
check "9b retried more than once" "$([[ $(grep -c disablesleep $D/sudo_calls) -ge 2 ]] && echo yes || echo no)" yes
check "9c no direct pmset call bypassing sudo" "$(cat $D/calls)" ""
rm -f "$D/sudo_refuses"; sleep 2
check "9d recovers once sudo works again" "$(cat $D/state) $(alive)" "0 no"

# 10. Root mode never calls sudo
: > "$D/sudo_calls"; start "$AC" 0; sleep 1; touch "$D/req"; sleep 2
check "10 root mode: no sudo calls" "$(cat $D/sudo_calls)" ""

# 11. Lid closed when the timer ends -> off first, then put the Mac to sleep, then exit
start "$AC" $(( $(date +%s) + 1 )) "$LID_SHUT"; sleep 3
check "11a lid closed: one off call" "$(cat $D/calls)" "disablesleep 0"
check "11b then one sleepnow" "$(cat $D/sleep_calls)" "sleepnow"
check "11c helper exited and removed its job" "$(alive) $(cat $D/lc_calls)" "no $REMOVED"

# 12. Lid closed on an outside display (closing it does not sleep the Mac) -> off, but no sleepnow
start "$AC" 0 "$LID_SHUT_ON_DISPLAY"; sleep 1; touch "$D/req"; sleep 2
check "12 lid closed on a display: off, no sleepnow" "$(cat $D/calls) [$(cat $D/sleep_calls)]" "disablesleep 0 []"

# 13. Lid open -> no sleepnow
start "$AC" 0; sleep 1; touch "$D/req"; sleep 2
check "13 lid open: off, no sleepnow" "$(cat $D/calls) [$(cat $D/sleep_calls)]" "disablesleep 0 []"

# 14. Lid closed, but sleep was switched back on elsewhere -> helper exits and never sleeps the Mac
start "$AC" 0 "$LID_SHUT"; sleep 1; echo 0 > "$D/state"; sleep 2
check "14 off elsewhere, lid closed: no off call, no sleepnow" "$(alive) [$(cat $D/calls)] [$(cat $D/sleep_calls)]" "no [] []"

# 15. Lid state cannot be read -> no sleepnow
start "$AC" 0 "no lid lines here"; sleep 1; touch "$D/req"; sleep 2
check "15 unknown lid state: off, no sleepnow" "$(cat $D/calls) [$(cat $D/sleep_calls)]" "disablesleep 0 []"

# 16. Sudo mode, lid closed: only the off goes through sudo (the rule allows nothing else)
rm -f "$D/sudo_refuses"; startsudo "$LID_SHUT"; sleep 1; touch "$D/req"; sleep 2
check "16a sudo mode: sudo only for the off" "$(cat $D/sudo_calls)" "sudo -n $D/pmset -a disablesleep 0"
check "16b sleepnow called without sudo" "$(cat $D/sleep_calls)" "sleepnow"

# 17. Sudo refused, lid closed: the Mac is never put to sleep while lid sleep is still disabled
touch "$D/sudo_refuses"; startsudo "$LID_SHUT"; sleep 1; touch "$D/req"; sleep 3
check "17 cannot switch off -> no sleepnow" "$(alive) [$(cat $D/sleep_calls)]" "yes []"
rm -f "$D/sudo_refuses"; sleep 2; kill $HPID 2>/dev/null; wait $HPID 2>/dev/null

echo "== $pass passed, $fail failed =="
grep -c "'" "$ROOT/helper.sh" | sed 's/^/single quotes in helper.sh: /'
