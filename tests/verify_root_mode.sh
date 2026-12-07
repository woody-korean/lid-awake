#!/bin/zsh
# Waits (up to 10 min) for a root-owned helper to appear (user clicks "Restart auto-off" or a Turn ON item),
# then checks the real root path and switches Lid Awake OFF through the password-free off-request route.
set -u
APP=~/Applications/"Lid Awake.app"/Contents/MacOS/LidAwake
REQ="$HOME/Library/Application Support/LidAwake/off-request"
flag() { pmset -g | awk '/SleepDisabled/ {print $2}'; }
roothelpers() { ps -axwwo user=,args= | awk '$1=="root" && /lidawake-helper/' | wc -l | tr -d ' '; }
pass=0; fail=0
check() { if [[ "$2" == "$3" ]]; then echo "PASS $1"; ((pass++)); else echo "FAIL $1: expected [$3] got [$2]"; ((fail++)); fi; }

for i in {1..300}; do [[ "$(roothelpers)" -ge 1 ]] && break; sleep 2; done
[[ "$(roothelpers)" -ge 1 ]] || { echo "TIMEOUT: no root helper appeared within 10 minutes"; exit 1; }
echo "root helper seen at $(date '+%H:%M:%S')"; sleep 4

check "1 exactly one root helper, still alive after the password prompt closed" "$(roothelpers)" 1
check "2 lid sleep disabled" "$(flag)" 1
echo "--- menu while ON ---"; "$APP" --print-menu; echo "---"
check "3 menu has no 'auto-off isn't running' warning" "$("$APP" --print-menu | grep -c 'running')" 0

T0=$(date +%s); touch "$REQ"
for i in {1..20}; do [[ "$(flag)" == 0 ]] && break; sleep 0.5; done
check "4 off-request -> normal sleep, no password" "$(flag)" 0
echo "   took $(( $(date +%s) - T0 )) s"
sleep 2
check "5 helper exited" "$(roothelpers)" 0
sleep 12
check "6 launchd did not restart it" "$(roothelpers)" 0
check "7 app cleaned up the off-request file" "$([[ -e $REQ ]] && echo present || echo removed)" removed
check "8 setting left OFF" "$(flag)" 0
echo "== $pass passed, $fail failed =="
