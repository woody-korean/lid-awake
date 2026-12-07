#!/bin/zsh
# Runs the app's real Turn ON AppleScript as the normal user (no admin), with /usr/bin/pmset swapped for
# the fake one. launchctl is real, so the helper runs as a launchd job in your user domain, like it will
# in the system domain as root. Checks quoting end to end, the launchd lifecycle, and that a Turn ON
# whose helper does not start switches lid sleep back on.
set -u
L=${0:A:h:h}
D=$L/build/drytest
[[ -x $D/pmset && -x $D/ioreg ]] || zsh "$L/tests/test_helper.sh" >/dev/null   # creates the fake pmset and ioreg
APP="$L/build/Lid Awake.app/Contents/MacOS/LidAwake"
REQ="$HOME/Library/Application Support/LidAwake/off-request"
JOB=local.lidawake.helper
pass=0; fail=0
check() { if [[ "$2" == "$3" ]]; then echo "PASS $1"; ((pass++)); else echo "FAIL $1: expected [$3] got [$2]"; ((fail++)); fi; }
helpers() { pgrep -f lidawake-helper | wc -l | tr -d ' '; }

echo 0 > "$D/state"; : > "$D/calls"; rm -f "$REQ"; launchctl remove $JOB 2>/dev/null
printf "%s\n" $'Now drawing from \'AC Power\'\n -InternalBattery-0 (id=1)\t67%; charging; present: true' > "$D/batt"
printf '      "AppleClamshellCausesSleep" = Yes\n      "AppleClamshellState" = No\n' > "$D/lid"   # lid open

EXP=$(( $(date +%s) + 3600 ))
"$APP" --print-on-script $EXP \
  | sed -e "s#/usr/bin/pmset#$D/pmset#g" -e "s#/usr/sbin/ioreg#$D/ioreg#g" \
        -e 's# with prompt ".*" with administrator privileges$##' > "$D/on.applescript"
check "0 admin clause stripped for the test" "$(grep -c 'administrator' $D/on.applescript)" 0

osascript "$D/on.applescript"; check "1 osascript returned at once" "$?" 0
sleep 2
check "2 lid sleep disabled via fake pmset" "$(cat $D/state)" 1
check "3 one disablesleep 1 call" "$(cat $D/calls)" "disablesleep 1"
check "4 launchd job exists" "$(launchctl list | grep -c $JOB)" 1
HP=$(pgrep -f lidawake-helper)
check "5 exactly one helper running" "$(helpers)" 1
ARGS=$(ps -o args= -p $HP)
check "6 helper got the off-request path with its space" "$([[ $ARGS == *"lidawake-helper $REQ $EXP 20" ]] && echo ok || echo "$ARGS" | tail -c 120)" ok

osascript "$D/on.applescript"; sleep 2
HP2=$(pgrep -f lidawake-helper)
check "7 second ON keeps exactly one helper" "$(helpers)" 1
check "8 and it is a new one" "$([[ $HP2 != $HP ]] && echo new || echo same)" new

mkdir -p "${REQ:h}"; touch "$REQ"; sleep 4
check "9 off-request -> lid sleep re-enabled" "$(cat $D/state)" 0
check "10 calls: on, on, off" "$(tr '\n' ' ' < $D/calls)" "disablesleep 1 disablesleep 1 disablesleep 0 "
check "11 helper gone" "$(helpers)" 0
check "12 launchd job removed" "$(launchctl list | grep -c $JOB)" 0
sleep 11
check "13 launchd did not restart it" "$(helpers) $(launchctl list | grep -c $JOB)" "0 0"

# Never ON without a helper. "launchctl submit" can say it worked without starting anything, so here it
# is swapped for /usr/bin/true: the job is then missing and the script has to switch lid sleep back on.
rm -f "$REQ"; echo 0 > "$D/state"; : > "$D/calls"
sed 's#/bin/launchctl submit#/usr/bin/true submit#' "$D/on.applescript" > "$D/on_nohelper.applescript"
check "14 test script really skips the submit" "$(grep -c '/bin/launchctl submit' $D/on_nohelper.applescript)" 0
ERR=$(osascript "$D/on_nohelper.applescript" 2>&1); check "15 ON fails when the helper job is missing" "$?" 1
check "16 the error says why" "$([[ $ERR == *"could not start its auto-off"* ]] && echo ok || echo "$ERR")" ok
check "17 lid sleep switched back on" "$(cat $D/state)" 0
check "18 calls: on, then off again" "$(tr '\n' ' ' < $D/calls)" "disablesleep 1 disablesleep 0 "
check "19 no helper and no job left" "$(helpers) $(launchctl list | grep -c $JOB)" "0 0"
rm -f "$REQ"; launchctl remove $JOB 2>/dev/null
echo "== $pass passed, $fail failed =="
