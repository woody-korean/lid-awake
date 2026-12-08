# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

Lid Awake is a macOS menu bar app (one Swift file plus one POSIX sh script, no package manager, no Xcode project) that toggles `pmset -a disablesleep 1|0` so a MacBook keeps running with the lid closed. See [README.md](README.md) for the user-facing behaviour and the two modes (default = admin password + root helper; password-free = sudoers rule + user helper).

## Commands

The scripts are not executable; run them through `zsh`.

```bash
zsh build.sh                   # rm -rf build, then builds ./build/Lid Awake.app (swiftc, arm64, macOS 14+, ad-hoc signed)
zsh install.sh                 # kills the running app, replaces ~/Applications/Lid Awake.app, starts it
zsh tests/test_helper.sh       # helper.sh against fake pmset/sudo/launchctl/ioreg; needs no build
zsh tests/test_setup.sh        # password-free setup script against a temp folder; needs a build
zsh tests/test_on_command.sh   # real Turn ON script with a fake pmset but the real launchctl; needs a build
zsh tests/test_icon.sh         # cup animation frames exported as PNGs to build/icontest; needs a build
```

There is no test runner and no per-check selector: a "single test" is one script. Each prints `PASS`/`FAIL` lines and a `== N passed, M failed ==` summary. **The exit status is 0 even when checks fail, so read the summary line.** There is no linter.

Things the test scripts assume:

- `test_setup.sh` and `test_on_command.sh` run the binary in `build/`, so rebuild after editing `main.swift` or `helper.sh`. `build.sh` wipes `build/`, including the tests' scratch folders (`build/drytest`, `build/setuptest`).
- The tests are timing-based (`sleep`) and `test_helper.sh` and `test_on_command.sh` share `build/drytest`. Run them one at a time, never in parallel.
- `test_on_command.sh` uses the real launchd label (`local.lidawake.helper`) and the real off-request file. Run it only while Lid Awake is OFF (`pmset -g | grep SleepDisabled` shows `0`), or it will remove or trigger the real safety helper.
- `test_on_command.sh` counts helpers with `pgrep -f lidawake-helper`, which matches any process whose command line contains that text. Run it as a command of its own (`zsh tests/test_on_command.sh > build/out.txt`), not inside a longer command line that also mentions the tag; otherwise the shell running it can be counted as a second helper and checks fail for no real reason.
- `tests/verify_root_mode.sh` and `tests/verify_pwfree.sh` are different: they run the *installed* app in `~/Applications`, really switch lid-closed mode on and off, and wait up to 10 minutes for the user to click something. Don't run them unless asked.

After anything that might have touched the real setting, confirm `pmset -g | grep SleepDisabled` is back to `0`.

## Architecture

**Build-time embedding.** `build.sh` wraps `helper.sh` in a Swift raw string (`let helperScript = #"""…"""#`) and writes it to `build/HelperScript.swift`, which is compiled together with `main.swift`. Consequences:

- `main.swift` does not compile on its own; `helperScript` is defined only in the generated file.
- `helper.sh` is never run from a file. Its text is passed to `/bin/sh -c`, so root never executes an editable script. It must stay POSIX sh and must not contain `"""#`. It currently has no single quotes, and `test_helper.sh` prints that count on its last line; in the password path the text is shell-quoted and then placed inside an AppleScript string.
- `build.sh` also copies the sources into the bundle (`Contents/Resources/source`). A new source file has to be added to both the `swiftc` line and the `cp` line.

**Helper invocation.** The helper runs as a launchd job submitted with `launchctl submit -l local.lidawake.helper -- /bin/sh -c <script> <tag> <off-request path> <expiry epoch> <min battery> [sudo]`. `$0` is the tag `lidawake-helper`; the app finds a running helper with `pgrep -f` on that tag, which is why `onCommand` builds it as `"$n-helper"` (so the launching command line never matches). The trailing `sudo` (`$4` in the script, since the tag is `$0`) selects user mode; without it the helper assumes it is root. The helper switches sleep back on (`disablesleep 0`, through `sudo -n` in user mode). If `ioreg` then reports both `AppleClamshellState = Yes` and `AppleClamshellCausesSleep = Yes` (lid closed, no outside display), it runs `pmset sleepnow`, directly and never through sudo. Finally it removes its own launchd job, because launchd would otherwise restart it. It never sleeps the Mac on the path where it finds sleep already back on.

**State.** Nothing in the app is authoritative for on/off: `sleepDisabled()` re-reads `pmset -g` every time. The only persisted value is `expiry` (UserDefaults, domain `local.lidawake`), used for display, for guessing why it turned off, and as the deadline when `restartAutoOff` starts a new helper. The app, the helper and the tests talk through three things: the `SleepDisabled` flag, the off-request file in `~/Library/Application Support/LidAwake/`, and the launchd label.

**Turn ON** (`turnOn`) picks one of two paths: `sudoTurnOn` when `passwordFreeReady() && !rootHelperRunning()` (a root helper can only be replaced as root), otherwise `runAdmin(onCommand(…))`, an AppleScript `do shell script … with administrator privileges`. "Add 1 hour" and "Restart auto-off" are the same `turnOn` with a different duration; each replaces the helper.

Both paths keep one rule: lid sleep is never left disabled without a helper. `launchctl submit` exits 0 even when it does nothing (for example when the label already exists), so its status proves nothing. Both paths therefore check `launchctl list local.lidawake.helper` afterwards and run `disablesleep 0` if the job is missing. A failed Turn ON can therefore end a session that was already on; `turnOn` resyncs `lastOn` and `expiry` in that case.

**Turn OFF** (`turnOff`) cascades: `sudo -n pmset` if the rule is live → create the off-request file and wait up to 8 s for the helper → admin password prompt.

**Auto-off.** Timer and low battery are checked by the helper every 3 s. The overheating check is not in the helper: it lives in the app's 5 s `poll()` (`ProcessInfo.thermalState`), which asks the helper to stop via the off-request file.

**Cup animation.** The menu bar cup fills on Turn ON, drains on Turn OFF and sloshes on "Add 1 hour". Frames are drawn on demand by `cupImage(level:ripple:)`: the filled symbol below a rippled line, the outline symbol above it. `showCup(on:)` only animates when the shown state changes, and `play` runs a 30 fps timer for the length of one move (at most half a second) and then stops. Keep it that way: nothing may animate while the state is steady, because the app exists to save battery, and `Reduce motion` must skip the frames. `cupLow` and `cupHigh` are tied to the shape of the two SF Symbols: outside that range the symbols are identical, which is what lets every move end byte-for-byte on the plain symbol (`test_icon.sh` checks this, so it will fail if a new macOS redraws the cup). `--demo-icon` shows the moves in the menu bar without touching power settings.

**Debug flags and tests.** The `--print-on-script`, `--print-setup-script`, `--print-menu`, `--password-free-status`, `--sudo-on`, `--sudo-off`, `--icon-frames` branches at the top of `applicationDidFinishLaunching` exist so the tests can exercise the real generated scripts. The tests sandbox those scripts by `sed`-rewriting literal strings, so changing any of these silently breaks the sandboxing (the test would then hit the real system or stop matching):

- in `helper.sh`: the `PMSET=/usr/bin/pmset`, `SUDO=/usr/bin/sudo`, `LAUNCHCTL=/bin/launchctl`, `IOREG=/usr/sbin/ioreg` and `INTERVAL=3` lines
- in `main.swift`: `/usr/bin/pmset`, `/etc/sudoers.d/lidawake`, `-o root -g wheel `, the `/usr/sbin/visudo -c >/dev/null` check, `/bin/launchctl submit` (swapped for `/usr/bin/true` to test the missing-helper rollback), and the ` with prompt "…" with administrator privileges` tail produced by `adminSource`

The fake `pmset` records `sleepnow` in its own file (`build/drytest/sleep_calls`), separate from `calls`, because `test_on_command.sh` compares `calls` exactly.

When changing one of those strings, update the matching `sed` expression in `tests/test_helper.sh`, `tests/test_setup.sh` or `tests/test_on_command.sh` in the same change.

## Website and README pictures

`docs/` is the GitHub Pages site (https://woody-korean.github.io/lid-awake/), served as plain files (`.nojekyll`); nothing builds it. Preview it with any static server, for example `python3 -m http.server 4173 --directory docs`.

- `docs/index.html` is the whole page: inline CSS and JS, no external files. English is the HTML itself. Simplified Chinese is the `ZH` table in its script, keyed by `data-i18n`, plus the `T.zh` strings the script writes itself. A new or changed sentence needs both.
- The page repeats text from the app and the README. The demo's menu and notifications copy the wording of `rebuild()`, `turnOn`, `finishOff` and `poll` in `main.swift` (in `renderMenu`, and in the static menu in the HTML that shows without JavaScript). `docs/demo.svg`, the picture in the README, draws the same OFF menu. The helper loop from `helper.sh` and the README's "Not tested yet" list are copied too. When one of those changes, change the page and the picture with it.
- The demo's menu stays English in the Chinese version, because the app has no Chinese text.
- The cup on the page and in `docs/cup.svg` is drawn for the site (the `cup-bowl`, `cup-rim` and `cup-handle` shapes); it is not Apple's symbol. The page's cup animation uses the same frame levels as `CupMove.levels`.
