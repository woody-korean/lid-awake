# Lid Awake safety helper, run as a launchd job; Lid Awake starts it when you turn it ON.
# Its only action is switching normal sleep back on ("pmset -a disablesleep 0"). It does that when:
#   - the off-request file exists (Turn OFF in the menu, or the Mac got too hot), or
#   - the timer ran out (EXPIRY = epoch seconds; 0 = no limit), or
#   - the Mac runs on battery at or below MIN_BATTERY percent.
# MODE "sudo": it runs as you and switches sleep back on through the password-free sudo rule.
# Any other MODE: it runs as root (started after your password) and calls pmset directly.
# It stops quietly once normal sleep is back on, and removes its own launchd job, because
# launchd would otherwise restart it.
PMSET=/usr/bin/pmset
SUDO=/usr/bin/sudo
LAUNCHCTL=/bin/launchctl
LABEL=local.lidawake.helper
INTERVAL=3
REQ="$1"; EXPIRY="$2"; MIN_BATTERY="$3"; MODE="${4:-root}"
case "$EXPIRY" in ""|*[!0-9]*) EXPIRY=0 ;; esac
case "$MIN_BATTERY" in ""|*[!0-9]*) MIN_BATTERY=20 ;; esac
finish() { "$LAUNCHCTL" remove "$LABEL" >/dev/null 2>&1; exit 0; }
lid_flag() { "$PMSET" -g | /usr/bin/awk "/SleepDisabled/ {print \$2}"; }
turn_off() {
  if [ "$MODE" = "sudo" ]; then "$SUDO" -n "$PMSET" -a disablesleep 0; else "$PMSET" -a disablesleep 0; fi
}
while :; do
  [ "$(lid_flag)" = "1" ] || finish
  off=0
  if [ -n "$REQ" ] && [ -e "$REQ" ]; then off=1; fi
  if [ "$EXPIRY" -gt 0 ] && [ "$(/bin/date +%s)" -ge "$EXPIRY" ]; then off=1; fi
  batt=$("$PMSET" -g batt)
  case "$batt" in
    *"Battery Power"*)
      pct=$(printf "%s\n" "$batt" | /usr/bin/grep -Eo "[0-9]+%" | /usr/bin/head -1 | /usr/bin/tr -d "%")
      if [ -n "$pct" ] && [ "$pct" -le "$MIN_BATTERY" ]; then off=1; fi
      ;;
  esac
  if [ "$off" = 1 ]; then
    turn_off
    [ "$(lid_flag)" = "1" ] || finish     # if switching off failed, try again next round
  fi
  /bin/sleep "$INTERVAL"
done
