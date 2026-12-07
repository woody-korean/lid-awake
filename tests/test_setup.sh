#!/bin/zsh
# Runs the app's real password-free setup script as the normal user against a temporary folder
# (no admin, no change to /etc), and checks the validation and the rollback.
set -u
L=${0:A:h:h}
D=$L/build/setuptest; rm -rf "$D"; mkdir -p "$D/sudoers.d"
APP="$L/build/Lid Awake.app/Contents/MacOS/LidAwake"
pass=0; fail=0
check() { if [[ "$2" == "$3" ]]; then echo "PASS $1"; ((pass++)); else echo "FAIL $1: expected [$3] got [$2]"; ((fail++)); fi; }
transform() { sed -e "s#/etc/sudoers.d/lidawake#$D/sudoers.d/lidawake#g" -e 's#-o root -g wheel ##' \
  -e "s#/usr/sbin/visudo -c >/dev/null#/usr/sbin/visudo -cf $D/sudoers.d/lidawake >/dev/null#" \
  -e 's#/bin/launchctl remove local.lidawake.helper#/usr/bin/true#' \
  -e 's# with prompt ".*" with administrator privileges$##'; }

U=$(id -un)
"$APP" --print-setup-script "$U" | transform > "$D/setup.applescript"
check "0 no admin clause, no real /etc path left" "$(grep -cE 'administrator|/etc/sudoers' $D/setup.applescript)" 0
osascript "$D/setup.applescript" >/dev/null; check "1 setup script ran" "$?" 0
check "2 rule is exactly the two pmset commands" "$(cat $D/sudoers.d/lidawake)" \
  "$U ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 1, /usr/bin/pmset -a disablesleep 0"
check "3 mode 440" "$(stat -f %Lp $D/sudoers.d/lidawake)" 440
check "4 visudo accepts it" "$(/usr/sbin/visudo -cf $D/sudoers.d/lidawake >/dev/null 2>&1 && echo ok)" ok
check "5 temp file cleaned up" "$(ls /private/tmp/ | grep -c lidawake-sudoers)" 0

for bad in 'bad;user' 'a b' '-rf' 'x$(id)' '' 'ALL,root'; do
  check "6 rejects user name [$bad]" "$("$APP" --print-setup-script "$bad")" "INVALID USER"
done

# Rollback: a rule visudo rejects must never be installed
rm -f "$D/sudoers.d/lidawake"
"$APP" --print-setup-script "$U" | transform | sed 's#NOPASSWD: #NOPASSWD #' > "$D/broken.applescript"
osascript "$D/broken.applescript" >/dev/null 2>&1; check "7a broken rule -> script fails" "$?" 1
check "7b nothing installed" "$([[ -e $D/sudoers.d/lidawake ]] && echo installed || echo none)" none
check "7c temp file removed after failure" "$(ls /private/tmp/ | grep -c lidawake-sudoers)" 0
echo "== $pass passed, $fail failed =="
