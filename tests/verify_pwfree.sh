#!/bin/zsh
# Waits (up to 10 min) for the user's one setup click, then checks the installed sudo rule and the
# password-free ON/OFF paths on the real system. Leaves Lid Awake OFF.
set -u
APP=~/Applications/"Lid Awake.app"/Contents/MacOS/LidAwake
REQ="$HOME/Library/Application Support/LidAwake/off-request"
RULE=/etc/sudoers.d/lidawake
ME=$(id -un)
flag() { pmset -g | awk '/SleepDisabled/ {print $2}'; }
helpers() { ps -axwwo user=,args= | awk -v u="$ME" '$1==u && /lidawake-help[e]r/' | wc -l | tr -d ' '; }
roothelpers() { ps -axwwo user=,args= | awk '$1=="root" && /lidawake-help[e]r/' | wc -l | tr -d ' '; }
job() { launchctl list | grep -c local.lidawake.helper; }
allowed() { sudo -n -l "$@" >/dev/null 2>&1 && echo allowed || echo refused; }
# "sudo -l cmd" also says yes for commands your admin rule allows WITH a password, so the "still needs a
# password" checks really run harmless commands with -n instead.
nopw() { sudo -n "$@" >/dev/null 2>&1 && echo "ran without password" || echo "needs password"; }
pass=0; fail=0
check() { if [[ "$2" == "$3" ]]; then echo "PASS $1"; ((pass++)); else echo "FAIL $1: expected [$3] got [$2]"; ((fail++)); fi; }

for i in {1..300}; do [[ -e $RULE ]] && [[ "$("$APP" --password-free-status)" == ready ]] && break; sleep 2; done
[[ -e $RULE ]] || { echo "TIMEOUT: password-free setup not done within 10 minutes"; exit 1; }
echo "setup seen at $(date '+%H:%M:%S')"

echo "--- the rule ---"
check "1 rule file is root:wheel 440" "$(stat -f '%Su:%Sg %Lp' $RULE)" "root:wheel 440"
check "2 'disablesleep 1' allowed without password" "$(allowed /usr/bin/pmset -a disablesleep 1)" allowed
check "3 'disablesleep 0' allowed without password" "$(allowed /usr/bin/pmset -a disablesleep 0)" allowed
check "4 other pmset commands still need a password" "$(nopw /usr/bin/pmset -g)" "needs password"
check "5 sudo for anything else still needs a password" "$(nopw /usr/bin/true)" "needs password"
check "6 a shell still needs a password" "$(nopw /bin/sh -c true)" "needs password"
if [[ "$(flag)" == 1 ]]; then
  echo "--- Lid Awake was already ON (password route, root helper): password-free OFF ends it ---"
  check "7a OFF without a password" "$("$APP" --sudo-off)" off
  for i in {1..10}; do [[ "$(roothelpers)" == 0 ]] && break; sleep 1; done
  check "7b root helper saw it and exited" "$(roothelpers) $(flag)" "0 0"
else
  check "7 no root helper running" "$(roothelpers)" 0
fi

echo "--- password-free ON, then OFF via the helper ---"
check "8 ON without a password" "$("$APP" --sudo-on 3600)" on
sleep 2
check "9 lid sleep disabled" "$(flag)" 1
check "10 one helper, running as $ME (not root)" "$(helpers) $(roothelpers)" "1 0"
check "11 helper is a launchd user job" "$(job)" 1
echo "--- menu while ON ---"; "$APP" --print-menu; echo "---"
check "11b menu offers Add 1 hour while a timer runs" "$("$APP" --print-menu | grep -c 'Add 1 hour')" 1
T0=$(date +%s); touch "$REQ"
for i in {1..20}; do [[ "$(flag)" == 0 ]] && break; sleep 0.5; done
check "12 helper switched sleep back on through sudo" "$(flag)" 0
echo "   took $(( $(date +%s) - T0 )) s"
sleep 2
check "13 helper exited, job removed" "$(helpers) $(job)" "0 0"
sleep 12
check "14 launchd did not restart it" "$(helpers) $(job)" "0 0"
check "15 app cleaned up the off-request file" "$([[ -e $REQ ]] && echo present || echo removed)" removed

echo "--- password-free ON, then direct OFF (the menu's Turn OFF) ---"
check "16 ON again" "$("$APP" --sudo-on 60)" on
sleep 1
check "17 OFF without a password" "$("$APP" --sudo-off)" off
check "18 lid sleep back to normal" "$(flag)" 0
sleep 5
check "19 helper noticed and exited" "$(helpers) $(job)" "0 0"
echo "== $pass passed, $fail failed =="
