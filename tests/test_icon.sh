#!/bin/zsh
# Checks the menu bar cup animations by having the app write every frame as a PNG (--icon-frames).
# Nothing here touches the power settings or the menu bar. Look at the frames in build/icontest
# to see the moves; run the app with --demo-icon to watch them in the menu bar.
set -u
L=${0:A:h:h}
D=$L/build/icontest; rm -rf "$D"
APP="$L/build/Lid Awake.app/Contents/MacOS/LidAwake"
pass=0; fail=0
check() { if [[ "$2" == "$3" ]]; then echo "PASS $1"; ((pass++)); else echo "FAIL $1: expected [$3] got [$2]"; ((fail++)); fi; }
count() { ls "$D" 2>/dev/null | grep -c "^$1-[0-9][0-9]\.png$"; }
last() { ls "$D"/$1-*.png | tail -1; }
same() { cmp -s "$1" "$2" && echo same || echo different; }

"$APP" --icon-frames "$D" >/dev/null; check "1 frames written" "$?" 0
check "2 the two plain cups are there" "$([[ -s $D/off.png && -s $D/on.png ]] && echo ok)" ok
check "3 the plain cups differ" "$(same $D/off.png $D/on.png)" different
check "4 no empty image" "$(find "$D" -name '*.png' -size 0 | wc -l | tr -d ' ')" 0

# Every move ends exactly on the plain cup for its end state, so nothing jumps when it stops.
check "5 fill ends on the full cup" "$(same "$(last fill)" $D/on.png)" same
check "6 drain ends on the empty cup" "$(same "$(last drain)" $D/off.png)" same
check "7 slosh ends on the full cup" "$(same "$(last slosh)" $D/on.png)" same

# The moves really move: a frame from the middle is neither plain cup.
for move in fill drain slosh; do
  mid=$D/$move-06.png
  check "8 $move is in between halfway" "$(same $mid $D/on.png) $(same $mid $D/off.png)" "different different"
done

# Kept short: at 30 frames a second, 15 frames is half a second.
for move in fill drain slosh; do
  n=$(count $move)
  check "9 $move has frames, and at most half a second of them ($n)" "$([[ $n -ge 6 && $n -le 15 ]] && echo ok)" ok
done
echo "== $pass passed, $fail failed =="
