<div align="center">

<img src="docs/cup.svg" width="72" alt="">

# Lid Awake

**Close the lid. Keep it running.**

[Website and live demo](https://woody-korean.github.io/lid-awake/) · [简体中文](https://woody-korean.github.io/lid-awake/?lang=zh) · [Install](#build-and-install) · [How it works](#how-it-works)

<a href="https://woody-korean.github.io/lid-awake/"><img src="docs/demo.svg" width="720" alt="A MacBook with the Lid Awake menu open under the cup in its menu bar. The menu says: Lid Awake is OFF. Stay awake with the lid closed: for 1 hour, for 3 hours, or until I turn it off."></a>

</div>

A small macOS menu bar app that keeps a MacBook running with the lid closed — for example, to let a long job keep working while you carry the laptop somewhere — and switches normal sleep back on by itself.

Under the hood it toggles `pmset -a disablesleep 1|0`. macOS's own keep-awake tools (`caffeinate`, Amphetamine-style apps) only stop *idle* sleep; closing the lid still sleeps the Mac unless an external display is connected.

> [!NOTE]
> `disablesleep` is undocumented, so treat it as "works on the Macs it was tested on" (Apple Silicon, macOS 26).

## Build and install

Needs Xcode (or the Command Line Tools) for `swiftc`. Builds for Apple Silicon, macOS 14 or later.

```bash
git clone https://github.com/woody-korean/lid-awake.git
cd lid-awake
zsh build.sh      # builds ./build/Lid Awake.app (ad-hoc signed)
zsh install.sh    # copies it to ~/Applications and starts it
```

Then look for the cup in the menu bar. To remove it again, see [Uninstall](#uninstall).

## Using it

Click the cup in the menu bar (outline = off, filled = on):

- **For 1 hour / For 3 hours / Until I turn it off** — keeps the Mac awake with the lid closed. With a timer, the time left shows next to the cup.
- **Turn OFF** — back to normal sleep.
- **Add 1 hour** — while a timer is running, moves its end one hour later. Without password-free mode this asks for your password, like turning on.
- **Don’t ask for my password…** — optional, see below.

The cup fills when Lid Awake turns on, drains when it turns off, and sloshes when you add an hour. Each takes under half a second and nothing moves in between. With **Reduce motion** on in System Settings the cup just switches.

It turns itself off when the timer ends, when the battery drops to 20% while unplugged, or when the Mac gets hot (the hot check needs the menu bar app to be running). A notification says why. If the lid is closed at that moment, it also puts the Mac to sleep, the way a closed Mac normally is. With the lid closed on an outside display, where closing the lid doesn't sleep the Mac, it leaves the Mac awake.

> [!WARNING]
> **Don't leave a closed, awake laptop in a zipped bag.** A MacBook Air has no fan; it will get hot and throttle, and the battery drains faster.

## How it works

Turning on starts a small **safety helper** ([`helper.sh`](helper.sh)) as a launchd job (`local.lidawake.helper`). Every 3 seconds it checks the timer, the battery, and an off-request file (`~/Library/Application Support/LidAwake/off-request`). When any of them says stop, it switches normal sleep back on, removes its own launchd job (launchd would otherwise restart it), and exits. Turn OFF in the menu just creates the off-request file, so it never needs a password.

Right after switching normal sleep back on, the helper asks macOS (`ioreg`) two things: is the lid closed, and does a closed lid sleep this Mac right now. Only when both are yes does it run `pmset sleepnow`.

Lid-closed mode is never left on without the helper. `launchctl submit` can report success without starting anything, so Turn ON looks the job up afterwards; if it isn't there, it switches normal sleep back on and shows an error.

### Two modes

| | Default | Password-free (opt-in) |
|---|---|---|
| Turn ON | asks for your admin password | no prompt |
| Turn OFF | no prompt | no prompt |
| Helper runs as | root (system launchd job) | you (user launchd job) |
| Changes to your Mac | none | adds `/etc/sudoers.d/lidawake` |

**Password-free mode** adds exactly this sudoers rule (your account name in front):

```
you ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 1, /usr/bin/pmset -a disablesleep 0
```

Only those two command lines become password-free — other `pmset` options, shells and everything else still ask. The trade-off: any app running under your account could also switch lid-closed mode on or off. Setup checks the rule with `visudo -cf` in a root-only temp file before installing it as `root:wheel 0440`, then checks the whole sudo setup and takes the file back out if that fails. Clicking the item again (it has a ✓) removes the rule; that asks for your password and turns Lid Awake off.

In the default mode the helper script is embedded in the app binary and passed to `/bin/sh -c`, so root never runs a separate, editable script file.

Every password or sudo action is logged to `~/Library/Application Support/LidAwake/log.txt`.

## Tests

None of these call the real `pmset`:

```bash
zsh tests/test_helper.sh       # helper logic with fake pmset/sudo/launchctl and a fake lid (36 checks)
zsh tests/test_setup.sh        # password-free setup script against a temp folder (15 checks)
zsh tests/test_on_command.sh   # the app's real Turn ON script, run as you with a fake pmset (20 checks)
zsh tests/test_icon.sh         # the cup animations, frame by frame as PNGs in build/icontest (13 checks)
```

Run `test_on_command.sh` only while Lid Awake is off. It uses the real launchd job name (`local.lidawake.helper`) and the real off-request file, so if Lid Awake is on it can stop the real safety helper or make it switch Lid Awake off.

These two run against the installed app and **do** switch lid-closed mode on and off. Each waits for one click from you:

```bash
zsh tests/verify_root_mode.sh  # waits for a password Turn ON, then tests the password-free OFF path
zsh tests/verify_pwfree.sh     # waits for password-free setup, then checks the rule and ON/OFF
```

Debug flags on the binary (`build/Lid Awake.app/Contents/MacOS/LidAwake`): `--print-menu`, `--print-on-script <expiry>`, `--print-setup-script <user>`, `--password-free-status`, `--sudo-on <seconds>`, `--sudo-off`, `--icon-frames <folder>` (write every cup frame as a PNG), `--demo-icon` (a second cup plays the animations in the menu bar for 10 seconds, then quits; changes nothing), `--background` (start without opening the menu).

## Not tested yet

- How the notifications look
- How the cup animations look in the real menu bar (checked only as exported frames)
- The overheating cut-off
- Running lid-closed on battery alone (the 20% cut-off covers it)
- Logging out while on in password-free mode (the user-level helper stops with your session)
- Going to sleep when it turns itself off with the lid closed, and staying awake on an outside display (both tested only with a fake lid)
- **Add 1 hour** in the default (password) mode, where it has to replace a running root helper. In password-free mode, turning on twice in a row was checked on the real system and replaced the helper; clicking the menu item itself was not
- The switch back to normal sleep when the helper can't start. It is tested for the password Turn ON script with a fake `pmset`, but not for the password-free path and not on the real system

## Uninstall

1. If **Don’t ask for my password** has a ✓, click it to remove the rule (or: `sudo rm /etc/sudoers.d/lidawake`).
2. Turn Lid Awake off, then quit it.
3. Delete `~/Applications/Lid Awake.app`, `~/Library/Application Support/LidAwake`, and run `defaults delete local.lidawake`.
4. Check that normal sleep is on: `pmset -g | grep SleepDisabled` should show `0` (fix with `sudo pmset -a disablesleep 0`).

## Borrowed ideas

- Sleeping the Mac when a session ends with the lid closed, and adding time to a running session: [krishhgg/Insomnia](https://github.com/krishhgg/Insomnia).
- Never switching sleep off unless something is in place to switch it back on: [felix-hh/insomnia](https://github.com/felix-hh/insomnia).

## License

[MIT](LICENSE).
