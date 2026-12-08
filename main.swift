// Lid Awake — menu bar switch for "keep the Mac awake with the lid closed" (pmset disablesleep).
// Turn ON starts a small safety helper (see helper.sh) that switches normal sleep back on when the timer
// ends, the battery runs low, or you press Turn OFF. Without the optional password-free rule, Turn ON asks
// for your password and the helper runs as root; with it, nothing asks and the helper runs as you.
import AppKit

private let pmsetPath = "/usr/bin/pmset"
private let helperTag = "lidawake-helper"
private let minBattery = 20

// MARK: - System helpers

@discardableResult
private func run(_ path: String, _ args: [String]) -> (status: Int32, out: String) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = FileHandle.nullDevice
    do { try p.run() } catch { return (-1, "") }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return (p.terminationStatus, String(decoding: data, as: UTF8.self))
}

private func sleepDisabled() -> Bool {
    for line in run(pmsetPath, ["-g"]).out.split(separator: "\n") {
        let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
        if parts.first == "SleepDisabled" { return parts.count > 1 && parts[1] == "1" }
    }
    return false
}

private func helperRunning() -> Bool { run("/usr/bin/pgrep", ["-f", helperTag]).status == 0 }

private struct Battery { let percent: Int?; let onBattery: Bool; let charging: Bool }

private func battery() -> Battery {
    let out = run(pmsetPath, ["-g", "batt"]).out
    var pct: Int?
    if let r = out.range(of: #"(\d+)%"#, options: .regularExpression) {
        pct = Int(out[r].dropLast())
    }
    return Battery(percent: pct,
                   onBattery: out.contains("Battery Power"),
                   charging: out.contains("; charging") || out.contains("charged"))
}

private func shellQuote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: #"'\''"#) + "'" }

private func asString(_ s: String) -> String {
    "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
}

private enum AdminResult { case ok, cancelled, failed(String) }

private func adminSource(_ cmd: String, prompt: String) -> String {
    "do shell script \(asString(cmd)) with prompt \(asString(prompt)) with administrator privileges"
}

private let helperLabel = "local.lidawake.helper"

/// Shell command for Turn ON: replace any old helper job, disable lid sleep, start a fresh helper.
/// The helper runs as a launchd job, so it lives on after this command (and its password prompt) ends.
/// The name tag is split ("$n-helper") so this command line itself never looks like a running helper.
/// Lid sleep is never left disabled without a helper: "launchctl submit" can report success without
/// starting anything, so the job is looked up afterwards, and if it is missing sleep goes back on.
private func onCommand(expiry exp: Int, offRequestPath: String) -> String {
    let startHelper = "/bin/launchctl submit -l \(helperLabel) -- /bin/sh -c \(shellQuote(helperScript)) "
        + "\"$n-helper\" \(shellQuote(offRequestPath)) \(exp) \(minBattery)"
    return [
        "n=lidawake",
        "/bin/launchctl remove \(helperLabel) >/dev/null 2>&1",
        "\(pmsetPath) -a disablesleep 1 && \(startHelper) && \(helperJobExists) && exit 0",
        "\(pmsetPath) -a disablesleep 0",
        "echo \(shellQuote(noHelperMessage)) >&2",
        "exit 1",
    ].joined(separator: "\n")
}

private let helperJobExists = "/bin/launchctl list \(helperLabel) >/dev/null 2>&1"
private let noHelperMessage = "Lid Awake could not start its auto-off, so it switched itself off again."

private let onPrompt = "Lid Awake wants to keep your Mac awake with the lid closed."
private let setupPrompt = "Lid Awake wants to let you turn it on and off without a password."
private let removePrompt = "Lid Awake wants to remove its password-free rule."

// MARK: - Password-free mode
// A sudoers rule that allows exactly two command lines without a password, and nothing else:
//   /usr/bin/pmset -a disablesleep 1    and    /usr/bin/pmset -a disablesleep 0
// In this mode the safety helper runs as you (launchd user job) and switches off through that rule.

private let sudoersPath = "/etc/sudoers.d/lidawake"     // no dot in the name: sudo skips such files
private let sudoPath = "/usr/bin/sudo"

private func validUserName(_ u: String) -> Bool {
    !u.isEmpty && u.count <= 64 && u.range(of: #"^[A-Za-z0-9_][A-Za-z0-9._-]*$"#, options: .regularExpression) != nil
}

private func sudoersRule(user: String) -> String {
    "\(user) ALL=(root) NOPASSWD: \(pmsetPath) -a disablesleep 1, \(pmsetPath) -a disablesleep 0"
}

/// Root command that installs the rule: check it in a root-only temp file, install it as root:wheel 0440,
/// and re-check the whole sudo setup (taking the file back out if that fails). A root helper that is
/// already running is left alone: it still switches sleep back on, and password-free Turn OFF ends it.
private func setupCommand(user: String) -> String? {
    guard validUserName(user) else { return nil }
    return [
        "set -e",
        "T=$(/usr/bin/mktemp /private/tmp/lidawake-sudoers.XXXXXX)",
        "trap '/bin/rm -f \"$T\"' EXIT",
        "/usr/bin/printf '%s\\n' \(shellQuote(sudoersRule(user: user))) > \"$T\"",
        "/usr/sbin/visudo -cf \"$T\" >/dev/null",
        "/usr/bin/install -m 0440 -o root -g wheel \"$T\" \(sudoersPath)",
        "if ! /usr/sbin/visudo -c >/dev/null 2>&1; then /bin/rm -f \(sudoersPath); echo 'sudo check failed; rule removed' >&2; exit 1; fi",
    ].joined(separator: "\n")
}

/// Root command that removes the rule. It also switches normal sleep back on, because a helper
/// running as you could no longer do that once the rule is gone.
private let removeCommand = "/usr/bin/pmset -a disablesleep 0; /bin/rm -f \(sudoersPath)"

/// True when the rule is installed and live: sudo confirms both commands are allowed without a password.
/// Checks the file first so sudo is never asked (and never logs) when the rule isn't there.
private func passwordFreeReady() -> Bool {
    guard FileManager.default.fileExists(atPath: sudoersPath) else { return false }
    return run(sudoPath, ["-n", "-l", pmsetPath, "-a", "disablesleep", "1"]).status == 0
        && run(sudoPath, ["-n", "-l", pmsetPath, "-a", "disablesleep", "0"]).status == 0
}

private func rootHelperRunning() -> Bool {
    run("/bin/ps", ["-axwwo", "user=,args="]).out.split(separator: "\n")
        .contains { $0.hasPrefix("root ") && $0.contains(helperTag) }
}

private enum SudoOn { case on, refused, noHelper }

/// Turn ON with no password: the sudo rule disables lid sleep, then a helper starts as a launchd user job.
private func sudoTurnOn(expiry exp: Int, offRequestPath: String) -> SudoOn {
    guard run(sudoPath, ["-n", pmsetPath, "-a", "disablesleep", "1"]).status == 0 else {
        log("password-free ON refused by sudo"); return .refused
    }
    log("password-free ON, expiry \(exp)")
    run("/bin/launchctl", ["remove", helperLabel])
    run("/bin/launchctl", ["submit", "-l", helperLabel, "--", "/bin/sh", "-c", helperScript, helperTag,
                           offRequestPath, String(exp), String(minBattery), "sudo"])
    // Never leave lid sleep disabled without a helper ("submit" can report success without starting one).
    guard run("/bin/launchctl", ["list", helperLabel]).status == 0 else {
        log("password-free ON: auto-off did not start, switching off again")
        sudoTurnOff()
        return .noHelper
    }
    return .on
}

@discardableResult
private func sudoTurnOff() -> Bool {
    let ok = run(sudoPath, ["-n", pmsetPath, "-a", "disablesleep", "0"]).status == 0
    log(ok ? "password-free OFF" : "password-free OFF refused by sudo")
    return ok
}

/// Runs a shell command as root. macOS shows its own password prompt.
private func runAdmin(_ cmd: String, prompt: String) -> AdminResult {
    var err: NSDictionary?
    NSAppleScript(source: adminSource(cmd, prompt: prompt))?.executeAndReturnError(&err)
    guard let err else { log("admin ok: \(prompt)"); return .ok }
    let num = err[NSAppleScript.errorNumber] as? Int ?? 0
    let msg = err[NSAppleScript.errorMessage] as? String ?? "Unknown error"
    if num == -128 { log("admin cancelled: \(prompt)"); return .cancelled }
    log("admin FAILED (\(num)): \(prompt) -> \(msg)")
    return .failed(msg)
}

private let logURL = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Library/Application Support/LidAwake/log.txt")

/// Appends one line to ~/Library/Application Support/LidAwake/log.txt (kept under 200 lines).
private func log(_ line: String) {
    let stamp = ISO8601DateFormatter().string(from: Date())
    var lines = (try? String(contentsOf: logURL, encoding: .utf8))?.split(separator: "\n").map(String.init) ?? []
    lines.append("\(stamp) \(line)")
    try? (lines.suffix(200).joined(separator: "\n") + "\n").write(to: logURL, atomically: true, encoding: .utf8)
}

private func notify(_ title: String, _ body: String) {
    NSAppleScript(source: "display notification \(asString(body)) with title \(asString(title))")?
        .executeAndReturnError(nil)
}

private func clock(_ epoch: TimeInterval) -> String {
    let f = DateFormatter()
    f.dateFormat = "HH:mm"
    return f.string(from: Date(timeIntervalSince1970: epoch))
}

private func remaining(_ seconds: TimeInterval) -> String {
    let m = max(0, Int(seconds.rounded(.up)) / 60)
    return m >= 60 ? "\(m / 60) h \(m % 60) min" : "\(m) min"
}

// MARK: - Cup animation
// The cup fills when Lid Awake turns on, drains when it turns off, and sloshes when you add time.
// Each is a short run of images drawn from the two cup symbols. Nothing moves in between, and
// nothing moves at all when "Reduce motion" is on in System Settings.

private let cupWave: CGFloat = 1.0        // height of the ripple on the coffee, in points
// The two symbols only differ between these two levels (under the saucer and over the rim they are
// the same), so the moves stay inside them: no frames where nothing changes, and each move ends
// exactly on the plain symbol. tests/test_icon.sh checks that.
private let cupLow: CGFloat = 0.05, cupHigh: CGFloat = 0.93

private func cupSymbol(on: Bool) -> NSImage? {
    let img = NSImage(systemSymbolName: on ? "cup.and.saucer.fill" : "cup.and.saucer",
                      accessibilityDescription: on ? "Lid Awake on" : "Lid Awake off")
    img?.isTemplate = true
    return img
}

/// The cup filled up to `level`: 0 is exactly the empty symbol, 1 is exactly the full one.
/// Below the rippled surface the full symbol shows, above it the empty one.
private func cupImage(level: CGFloat, ripple: CGFloat) -> NSImage? {
    guard let empty = cupSymbol(on: false), let full = cupSymbol(on: true) else { return nil }
    let size = empty.size
    let img = NSImage(size: size, flipped: false) { rect in
        let mid = -cupWave + level * (size.height + 2 * cupWave)
        func surface(_ x: CGFloat) -> NSPoint {
            NSPoint(x: x, y: mid + cupWave * sin(x / size.width * 4 * .pi + ripple))
        }
        func side(_ edge: CGFloat) -> NSBezierPath {     // everything between the surface and y = edge
            let path = NSBezierPath()
            path.move(to: NSPoint(x: 0, y: edge))
            for x in stride(from: CGFloat(0), through: size.width, by: 0.5) { path.line(to: surface(x)) }
            path.line(to: NSPoint(x: size.width, y: edge))
            path.close()
            return path
        }
        for (symbol, edge) in [(full, CGFloat(0)), (empty, size.height)] {
            NSGraphicsContext.saveGraphicsState()
            side(edge).addClip()
            symbol.draw(in: rect)
            NSGraphicsContext.restoreGraphicsState()
        }
        return true
    }
    img.isTemplate = true
    return img
}

private enum CupMove {
    case fill, drain, slosh
    /// Coffee level for each frame, at 30 frames a second.
    var levels: [CGFloat] {
        switch self {
        case .fill: return (1...12).map { cupLow + (cupHigh - cupLow) * CGFloat($0) / 12 }       // rises steadily, like pouring
        case .drain: return (1...10).map { cupHigh - (cupHigh - cupLow) * CGFloat($0) / 10 }
        case .slosh: return (1...12).map { cupHigh - 0.45 * sin(CGFloat($0) / 12 * .pi) }        // dips and comes back
        }
    }
    func frames() -> [NSImage] {
        levels.enumerated().compactMap { cupImage(level: $1, ripple: CGFloat($0) * 0.9) }
    }
}

/// PNG of an image, black on white and enlarged, so the frames can be looked at and compared.
private func cupPNG(_ img: NSImage, scale: CGFloat = 8) -> Data? {
    guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(img.size.width * scale),
                                     pixelsHigh: Int(img.size.height * scale), bitsPerSample: 8,
                                     samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                     colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
    rep.size = img.size                     // before the context is made, so one point covers `scale` pixels
    guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = ctx
    let rect = NSRect(origin: .zero, size: img.size)
    NSColor.white.setFill()
    rect.fill()
    img.draw(in: rect)
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])
}

// MARK: - App

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem?
    private let menu = NSMenu()
    private var pollTimer: Timer?
    private var lastOn = false
    private var userTurnedOff = false
    private var autoOffReason: String?
    private var warnedHot = false
    private var cupShowsOn: Bool?           // what the cup shows, or is moving towards
    private var cupTimer: Timer?
    private let defaults = UserDefaults.standard
    private let supportDir = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/LidAwake", isDirectory: true)
    private var offRequest: URL { supportDir.appendingPathComponent("off-request") }

    /// Epoch seconds when the timer ends; 0 = no limit.
    private var expiry: TimeInterval {
        get { defaults.double(forKey: "expiry") }
        set { defaults.set(newValue, forKey: "expiry") }
    }

    func applicationDidFinishLaunching(_ note: Notification) {
        let args = CommandLine.arguments
        try? FileManager.default.createDirectory(at: supportDir, withIntermediateDirectories: true)
        menu.autoenablesItems = false

        if args.contains("--print-menu") {            // debug: print the menu as text and quit
            rebuild()
            for item in menu.items {
                print(item.isSeparatorItem ? "----" : (item.isEnabled ? "[\(item.title)]" : item.title))
            }
            exit(0)
        }
        if let i = args.firstIndex(of: "--print-on-script"), i + 1 < args.count {   // debug: AppleScript for Turn ON
            print(adminSource(onCommand(expiry: Int(args[i + 1]) ?? 0, offRequestPath: offRequest.path),
                              prompt: onPrompt))
            exit(0)
        }
        if let i = args.firstIndex(of: "--print-setup-script") {     // debug: AppleScript for password-free setup
            let user = i + 1 < args.count ? args[i + 1] : NSUserName()
            print(setupCommand(user: user).map { adminSource($0, prompt: setupPrompt) } ?? "INVALID USER")
            exit(0)
        }
        if args.contains("--password-free-status") { print(passwordFreeReady() ? "ready" : "not set up"); exit(0) }
        if let i = args.firstIndex(of: "--sudo-on"), i + 1 < args.count {   // debug: password-free Turn ON, no fallback
            let secs = max(0, Int(args[i + 1]) ?? 0)
            let exp = secs > 0 ? Int(Date().timeIntervalSince1970) + secs : 0
            try? FileManager.default.removeItem(at: offRequest)
            let ok = sudoTurnOn(expiry: exp, offRequestPath: offRequest.path) == .on
            if ok { expiry = TimeInterval(exp) }
            print(ok ? "on" : "not on (see log.txt)"); exit(ok ? 0 : 1)
        }
        if args.contains("--sudo-off") { let ok = sudoTurnOff(); print(ok ? "off" : "sudo refused"); exit(ok ? 0 : 1) }
        if let i = args.firstIndex(of: "--icon-frames"), i + 1 < args.count {     // debug: write every cup frame as a PNG
            let dir = URL(fileURLWithPath: args[i + 1], isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            var images: [(String, NSImage?)] = [("off", cupSymbol(on: false)), ("on", cupSymbol(on: true))]
            for (name, move) in [("fill", CupMove.fill), ("drain", .drain), ("slosh", .slosh)] {
                for (n, frame) in move.frames().enumerated() { images.append((String(format: "%@-%02d", name, n + 1), frame)) }
            }
            for (name, img) in images {
                guard let img, let data = cupPNG(img) else { print("FAILED \(name)"); exit(1) }
                try? data.write(to: dir.appendingPathComponent(name + ".png"))
            }
            print("\(images.count) images"); exit(0)
        }
        if args.contains("--demo-icon") {      // debug: a second cup plays the animations for a few seconds, then quits
            statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            showCup(on: false)
            let steps: [(Double, () -> Void)] = [
                (1.0, { self.showCup(on: true) }), (2.5, { self.play(.slosh, endOn: true) }), (4.0, { self.showCup(on: false) }),
                (5.5, { self.showCup(on: true) }), (7.0, { self.play(.slosh, endOn: true) }), (8.5, { self.showCup(on: false) }),
                (10.0, { exit(0) }),
            ]
            for (delay, step) in steps { DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: step) }
            return
        }

        if let id = Bundle.main.bundleIdentifier,
           NSRunningApplication.runningApplications(withBundleIdentifier: id).count > 1 {
            NSApp.terminate(nil)
            return
        }

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        menu.delegate = self
        item.menu = menu
        statusItem = item
        lastOn = sleepDisabled()
        refreshIcon(on: lastOn)

        let timer = Timer(timeInterval: 5, repeats: true) { [weak self] _ in self?.poll() }
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer

        if !args.contains("--background") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.showMenu() }
        }
    }

    /// Opening the app again (Spotlight, Dock, Finder) drops the menu down.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showMenu()
        return false
    }

    private func showMenu() { statusItem?.button?.performClick(nil) }

    // MARK: Menu

    func menuNeedsUpdate(_ menu: NSMenu) { rebuild() }

    private func rebuild() {
        menu.removeAllItems()
        let on = sleepDisabled()
        refreshIcon(on: on)

        if on {
            menu.addItem(info("Lid Awake is ON", bold: true))
            menu.addItem(info(onDetail()))
            let b = battery()
            if let p = b.percent {
                menu.addItem(info("Battery \(p)%" + (b.onBattery ? " · on battery" : " · plugged in")))
            }
            let helperOK = helperRunning()
            if !helperOK {
                menu.addItem(info("Auto-off isn’t running (Mac restarted?)"))
            }
            menu.addItem(.separator())
            menu.addItem(action("Turn OFF", #selector(turnOff)))
            if expiry > Date().timeIntervalSince1970 {
                menu.addItem(action("Add 1 hour", #selector(addOneHour)))
            }
            if !helperOK {
                menu.addItem(action("Restart auto-off", #selector(restartAutoOff)))
            }
        } else {
            menu.addItem(info("Lid Awake is OFF", bold: true))
            menu.addItem(info("Your Mac sleeps when you close the lid."))
            menu.addItem(.separator())
            menu.addItem(NSMenuItem.sectionHeader(title: "Stay awake with the lid closed"))
            menu.addItem(action("For 1 hour", #selector(onOneHour)))
            menu.addItem(action("For 3 hours", #selector(onThreeHours)))
            menu.addItem(action("Until I turn it off", #selector(onNoLimit)))
        }
        menu.addItem(.separator())
        menu.addItem(info("Turns off by itself at \(minBattery)% battery or if the Mac gets hot"))
        let pwFree = action(passwordFreeReady() ? "Don’t ask for my password" : "Don’t ask for my password…",
                            #selector(togglePasswordFree))
        pwFree.state = passwordFreeReady() ? .on : .off
        menu.addItem(pwFree)
        menu.addItem(.separator())
        menu.addItem(action(on ? "Quit menu icon (stays ON)" : "Quit", #selector(quit)))
    }

    private func onDetail() -> String {
        let now = Date().timeIntervalSince1970
        if expiry > now { return "Until \(clock(expiry)) · \(remaining(expiry - now)) left" }
        return "No time limit · turn it off when you’re done"
    }

    private func info(_ title: String, bold: Bool = false) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        if bold {
            item.attributedTitle = NSAttributedString(string: title, attributes: [
                .font: NSFont.menuFont(ofSize: 0).withWeight(.semibold),
                .foregroundColor: NSColor.labelColor,
            ])
        }
        return item
    }

    private func action(_ title: String, _ sel: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: sel, keyEquivalent: "")
        item.target = self
        return item
    }

    /// Shows the cup for a state. A change of state fills or drains it; the same state leaves it alone.
    private func showCup(on: Bool) {
        guard let button = statusItem?.button, cupShowsOn != on else { return }
        let first = cupShowsOn == nil
        cupShowsOn = on
        if first { button.image = cupSymbol(on: on) } else { play(on ? .fill : .drain, endOn: on) }
    }

    /// Steps through the frames of a move, then leaves the plain symbol.
    private func play(_ move: CupMove, endOn on: Bool) {
        cupTimer?.invalidate()
        cupTimer = nil
        guard let button = statusItem?.button else { return }
        var frames = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? [] : move.frames()
        frames.append(cupSymbol(on: on) ?? NSImage())
        var next = 0
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] timer in
            button.image = frames[next]
            next += 1
            if next == frames.count { timer.invalidate(); self?.cupTimer = nil }
        }
        RunLoop.main.add(timer, forMode: .common)
        cupTimer = timer
        timer.fire()
    }

    private func refreshIcon(on: Bool) {
        guard let button = statusItem?.button else { return }
        showCup(on: on)
        let now = Date().timeIntervalSince1970
        if on && expiry > now {
            let m = Int((expiry - now).rounded(.up)) / 60
            button.title = m >= 60 ? String(format: " %d:%02d", m / 60, m % 60) : " \(m)m"
        } else {
            button.title = ""
        }
        button.imagePosition = .imageLeading
        button.toolTip = on ? "Lid Awake: ON" : "Lid Awake: OFF"
    }

    // MARK: Turning on and off

    @objc private func onOneHour() { turnOn(seconds: 3600) }
    @objc private func onThreeHours() { turnOn(seconds: 3 * 3600) }
    @objc private func onNoLimit() { turnOn(seconds: 0) }
    /// Moves the end time one hour later. Like every Turn ON, this replaces the helper with a new one.
    @objc private func addOneHour() {
        turnOn(seconds: max(0, Int(expiry - Date().timeIntervalSince1970)) + 3600)
    }
    /// Keeps the current end time (or no limit) and starts a new helper.
    @objc private func restartAutoOff() {
        let left = Int(expiry - Date().timeIntervalSince1970)
        turnOn(seconds: expiry > 0 ? max(60, left) : 0)
    }

    private func turnOn(seconds: Int) {
        let wasOn = lastOn
        try? FileManager.default.removeItem(at: offRequest)
        let exp = seconds > 0 ? Int(Date().timeIntervalSince1970) + seconds : 0

        // Password-free first. A root helper left from a password ON can only be replaced as root,
        // so in that case (and whenever sudo refuses) use the password path.
        var viaSudo = false
        var failure: String?
        if passwordFreeReady() && !rootHelperRunning() {
            switch sudoTurnOn(expiry: exp, offRequestPath: offRequest.path) {
            case .on: viaSudo = true
            case .noHelper: failure = noHelperMessage
            case .refused: break
            }
        }
        if !viaSudo && failure == nil {
            switch runAdmin(onCommand(expiry: exp, offRequestPath: offRequest.path), prompt: onPrompt) {
            case .cancelled: return
            case .failed(let msg): failure = msg
            case .ok: break
            }
        }
        if let failure {
            // A failed ON switches lid sleep back on, which also ends a session that was already on.
            lastOn = sleepDisabled()
            if !lastOn { expiry = 0 }
            refreshIcon(on: lastOn)
            showError("Couldn’t turn Lid Awake on.", failure)
            return
        }
        expiry = TimeInterval(exp)
        userTurnedOff = false
        autoOffReason = nil
        warnedHot = false
        lastOn = sleepDisabled()
        refreshIcon(on: lastOn)
        if wasOn && lastOn { play(.slosh, endOn: true) }     // it was already on: the cup just got topped up
        if lastOn {
            notify("Lid Awake: ON", seconds > 0
                   ? "Stays awake with the lid closed until \(clock(TimeInterval(exp)))."
                   : "Stays awake with the lid closed until you turn it off.")
        }
    }

    @objc private func turnOff() {
        userTurnedOff = true
        if passwordFreeReady() && sudoTurnOff() { finishOff(); return }
        if helperRunning() {
            // The helper sees this file within a few seconds and switches sleep back on: no password.
            FileManager.default.createFile(atPath: offRequest.path, contents: nil)
            waitForOff(until: Date().addingTimeInterval(8))
        } else {
            adminOff()
        }
    }

    private func waitForOff(until deadline: Date) {
        if !sleepDisabled() { finishOff(); return }
        if Date() > deadline { adminOff(); return }       // helper didn't respond: fall back to the password
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.waitForOff(until: deadline) }
    }

    private func adminOff() {
        switch runAdmin("\(pmsetPath) -a disablesleep 0",
                        prompt: "Lid Awake wants to let your Mac sleep normally again.") {
        case .ok: finishOff()
        case .cancelled: userTurnedOff = false
        case .failed(let msg): userTurnedOff = false; showError("Couldn’t turn Lid Awake off.", msg)
        }
    }

    private func finishOff() {
        try? FileManager.default.removeItem(at: offRequest)
        expiry = 0
        lastOn = sleepDisabled()
        refreshIcon(on: lastOn)
        if !lastOn { notify("Lid Awake: OFF", "Your Mac sleeps normally when you close the lid.") }
        userTurnedOff = false
    }

    // MARK: Watching

    private func poll() {
        let on = sleepDisabled()
        let state = ProcessInfo.processInfo.thermalState
        if on && (state == .serious || state == .critical) {
            if helperRunning() {
                if !FileManager.default.fileExists(atPath: offRequest.path) {
                    autoOffReason = "your Mac was getting hot"
                    FileManager.default.createFile(atPath: offRequest.path, contents: nil)
                }
            } else if passwordFreeReady() && sudoTurnOff() {
                autoOffReason = "your Mac was getting hot"
            } else if !warnedHot {
                warnedHot = true
                notify("Lid Awake: Mac is hot", "Open the lid or turn Lid Awake off.")
            }
        }
        if lastOn && !on && !userTurnedOff {
            notify("Lid Awake turned off", "Because \(offReason()). Your Mac sleeps normally again.")
            try? FileManager.default.removeItem(at: offRequest)
            expiry = 0
            autoOffReason = nil
        }
        lastOn = on
        refreshIcon(on: on)
    }

    private func offReason() -> String {
        if let r = autoOffReason { return r }
        if expiry > 0 && Date().timeIntervalSince1970 >= expiry - 5 { return "the timer ended" }
        let b = battery()
        if b.onBattery, let p = b.percent, p <= minBattery + 1 { return "the battery got low (\(p)%)" }
        return "it was switched off outside the app"
    }

    private func showError(_ title: String, _ detail: String) {
        let alert = frontAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.runModal()
    }

    // MARK: Password-free setup

    @objc private func togglePasswordFree() {
        let alert = frontAlert()
        if passwordFreeReady() {
            alert.messageText = "Ask for a password again?"
            alert.informativeText = "Lid Awake will remove its password-free rule. This also turns Lid Awake "
                + "off now. Turning it on will ask for your password again."
            alert.addButton(withTitle: "Remove")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            userTurnedOff = true
            switch runAdmin(removeCommand, prompt: removePrompt) {
            case .ok:
                finishOff()
                notify("Lid Awake", "Password-free mode removed. Turning on asks for your password again.")
            case .cancelled: userTurnedOff = false
            case .failed(let msg): userTurnedOff = false; showError("Couldn’t remove password-free mode.", msg)
            }
        } else {
            alert.messageText = "Turn on Lid Awake without a password?"
            alert.informativeText = "Lid Awake will add a rule to your Mac that lets your account run exactly two "
                + "commands without a password: keep the Mac awake with the lid closed, and let it sleep "
                + "normally again. Nothing else becomes password-free.\n\n"
                + "Any app running under your account could also switch this on or off. You enter your password "
                + "once now, and you can remove the rule from this menu at any time."
            alert.addButton(withTitle: "Set Up")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            guard let cmd = setupCommand(user: NSUserName()) else {
                showError("Couldn’t set up password-free mode.", "Your account name has characters Lid Awake can’t use safely.")
                return
            }
            switch runAdmin(cmd, prompt: setupPrompt) {
            case .cancelled: return
            case .failed(let msg): showError("Couldn’t set up password-free mode.", msg); return
            case .ok: break
            }
            let ready = passwordFreeReady()
            log("password-free setup finished, ready: \(ready)")
            if ready {
                notify("Lid Awake", "Password-free mode is on. Turning on and off no longer asks for your password.")
            } else {
                showError("Password-free mode didn’t take effect.",
                          "The rule was installed, but sudo doesn’t accept it. Turning on will keep asking for your password.")
            }
        }
    }

    private func frontAlert() -> NSAlert {
        NSApp.activate()
        let alert = NSAlert()
        alert.window.level = .floating
        return alert
    }

    @objc private func quit() { NSApp.terminate(nil) }
}

private extension NSFont {
    func withWeight(_ weight: NSFont.Weight) -> NSFont {
        NSFont.systemFont(ofSize: pointSize, weight: weight)
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
