import AppKit
import CoreGraphics
import Foundation
import IOKit.pwr_mgt
import ServiceManagement

// MARK: - Single-instance guard
let pidfilePath = "/tmp/wideawake.pid"
if let existing = try? String(contentsOfFile: pidfilePath, encoding: .utf8),
   let pid = Int32(existing.trimmingCharacters(in: .whitespacesAndNewlines)),
   pid != ProcessInfo.processInfo.processIdentifier,
   kill(pid, 0) == 0 {
    print("WideAwake is already running (PID \(pid)). Exiting.")
    exit(0)
}
try? String(ProcessInfo.processInfo.processIdentifier)
    .write(toFile: pidfilePath, atomically: true, encoding: .utf8)

final class Controller: NSObject, NSMenuDelegate {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let menu = NSMenu()
    private var timer: Timer?
    private var externalConnected = false
    private var signalSources: [DispatchSourceSignal] = []

    // MARK: - Start at Login (SMAppService → System Settings ▸ General ▸ Login Items)

    private let launchAtLoginKey = "launchAtLogin"

    private var launchAtLoginEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    private func ensureLaunchAtLogin() {
        if UserDefaults.standard.object(forKey: launchAtLoginKey) == nil {
            UserDefaults.standard.set(true, forKey: launchAtLoginKey)
        }
        let service = SMAppService.mainApp
        if UserDefaults.standard.bool(forKey: launchAtLoginKey) {
            if service.status != .enabled {
                do { try service.register() } catch { print("Start at Login registration failed: \(error)") }
            }
        } else if service.status == .enabled {
            do { try service.unregister() } catch { print("Start at Login unregister failed: \(error)") }
        }
    }

    @objc private func toggleLaunchAtLogin(_ sender: Any?) {
        let service = SMAppService.mainApp
        let nowOn = service.status != .enabled
        UserDefaults.standard.set(nowOn, forKey: launchAtLoginKey)
        do {
            if nowOn { try service.register() } else { try service.unregister() }
        } catch {
            print("Failed to update Start at Login: \(error)")
        }
        rebuildMenu()
    }

    // MARK: - Keep Awake
    private let keepAwakeKey = "keepAwake"

    // When off, WideAwake pauses and lets macOS sleep normally. The preference
    // persists across launches.
    private var keepAwakeEnabled: Bool {
        get {
            if UserDefaults.standard.object(forKey: keepAwakeKey) == nil {
                UserDefaults.standard.set(true, forKey: keepAwakeKey)
            }
            return UserDefaults.standard.bool(forKey: keepAwakeKey)
        }
        set { UserDefaults.standard.set(newValue, forKey: keepAwakeKey) }
    }

    // MARK: - Lid-Closed Mode
    private let lidClosedModeKey = "lidClosedMode"

    private func helperDaemonInstalled() -> Bool {
        FileManager.default.fileExists(atPath: helperPlistPath)
    }

    // Whether Lid-Closed Mode is switched on. Once the helper is installed this
    // is just a preference: toggling it only updates the state file, so no
    // administrator password is needed. The password is only for installing or
    // removing the privileged helper itself.
    private var lidClosedModeEnabled: Bool {
        get {
            if UserDefaults.standard.object(forKey: lidClosedModeKey) == nil {
                UserDefaults.standard.set(true, forKey: lidClosedModeKey)
            }
            return UserDefaults.standard.bool(forKey: lidClosedModeKey)
        }
        set { UserDefaults.standard.set(newValue, forKey: lidClosedModeKey) }
    }

    private func lidClosedModeActive() -> Bool {
        helperDaemonInstalled() && lidClosedModeEnabled
    }

    // Power assertions use the same mechanism as `caffeinate`, held directly.
    // If this app ever dies, macOS automatically releases the assertions.
    // Two assertions are held so the Mac behaves exactly as it does on AC power:
    //   PreventUserIdleSystemSleep -> system never idle-sleeps (like `sleep 0` on AC)
    //   PreventUserIdleDisplaySleep -> display never idle-sleeps (like `displaysleep 10` on AC)
    private var sysAssertionID: IOPMAssertionID = 0
    private var dispAssertionID: IOPMAssertionID = 0
    private var assertionHeld = false

    // State file watched by the privileged helper daemon.
    // "1" = the helper should run `pmset -a disablesleep 1` (lid closed stays awake)
    // "0" = the helper should run `pmset -a disablesleep 0` (normal sleep)
    // This is required because idle-sleep assertions cannot prevent clamshell (lid-close) sleep.
    private let stateFilePath = "/tmp/wideawake.state"

    private func writeState(_ wantAwake: Bool) {
        do { try (wantAwake ? "1" : "0").write(toFile: stateFilePath, atomically: true, encoding: .utf8) }
        catch { print("Failed to write state file: \(error)") }
    }

    private func holdAssertion() {
        guard !assertionHeld else { return }

        // 1) Prevent system idle sleep. Works on battery and AC alike.
        var sysID: IOPMAssertionID = 0
        let sysResult = IOPMAssertionCreateWithName(
            "PreventUserIdleSystemSleep" as CFString,
            IOPMAssertionLevel(255), // kIOPMAssertionLevelOn
            "WideAwake" as CFString,
            &sysID
        )

        // 2) Prevent display idle sleep so the external monitor stays on
        var dispID: IOPMAssertionID = 0
        let dispResult = IOPMAssertionCreateWithName(
            "PreventUserIdleDisplaySleep" as CFString,
            IOPMAssertionLevel(255), // kIOPMAssertionLevelOn
            "WideAwake" as CFString,
            &dispID
        )

        if sysResult == kIOReturnSuccess {
            sysAssertionID = sysID
            print("Holding system sleep assertion (ID \(sysID))")
        } else {
            print("Failed system sleep assertion (IOReturn \(sysResult))")
        }
        if dispResult == kIOReturnSuccess {
            dispAssertionID = dispID
            print("Holding display sleep assertion (ID \(dispID))")
        } else {
            print("Failed display sleep assertion (IOReturn \(dispResult))")
        }

        assertionHeld = true
        // Only ask the helper to disable lid-closed sleep when Lid-Closed Mode is on.
        writeState(lidClosedModeActive())
    }

    // Re-sends the current awake + Lid-Closed Mode state to the helper.
    private func syncHelperState() {
        writeState(assertionHeld && lidClosedModeActive())
    }

    private func releaseAssertion() {
        guard assertionHeld else { return }
        if sysAssertionID != 0 {
            IOPMAssertionRelease(sysAssertionID)
            sysAssertionID = 0
        }
        if dispAssertionID != 0 {
            IOPMAssertionRelease(dispAssertionID)
            dispAssertionID = 0
        }
        assertionHeld = false
        print("Released prevent-sleep assertions")
        writeState(false)
    }

    // MARK: - Display info

    // Native display detection. No subprocess.
    private func externalDisplayConnected() -> Bool {
        var count: UInt32 = 0
        CGGetActiveDisplayList(0, nil, &count)
        guard count > 0 else { return false }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        var realCount: UInt32 = 0
        CGGetActiveDisplayList(count, &ids, &realCount)
        for id in ids.prefix(Int(realCount)) where CGDisplayIsBuiltin(id) == 0 {
            return true
        }
        return false
    }

    private func externalDisplayNames() -> [String] {
        var names: [String] = []
        for screen in NSScreen.screens {
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID,
                  CGDisplayIsBuiltin(number) == 0 else { continue }
            let name = screen.localizedName
            names.append(name.isEmpty ? "External Display" : name)
        }
        return names
    }

    private func statusDetailText() -> String {
        let names = externalDisplayNames()
        return names.isEmpty ? "No external display" : names.joined(separator: " + ") + " connected"
    }

    // MARK: - UI

    private func symbolImage(_ name: String) -> NSImage? {
        let config = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)
        let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(config)
        image?.isTemplate = true
        return image
    }

    private func updateIcon() {
        let symbol = assertionHeld ? "sun.max.fill" : "moon"
        let config = NSImage.SymbolConfiguration(pointSize: 14, weight: .semibold)
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: assertionHeld ? "Keeping Mac Awake" : "Allowing Sleep")?
            .withSymbolConfiguration(config)
        image?.isTemplate = true
        if let image {
            statusItem.button?.image = image
            statusItem.button?.title = ""
        } else {
            // Fallback if SF Symbols are unavailable
            statusItem.button?.image = nil
            statusItem.button?.title = assertionHeld ? "●" : "○"
        }

        if !keepAwakeEnabled {
            statusItem.button?.toolTip = "WideAwake: paused, normal sleep allowed"
        } else {
            statusItem.button?.toolTip = assertionHeld
                ? "WideAwake: keeping Mac awake"
                : "WideAwake: allowing normal sleep"
        }
    }

    private func rebuildMenu() {
        populateMenu(menu)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        populateMenu(menu)
    }

    @discardableResult
    private func addItem(_ menu: NSMenu,
                         title: String,
                         symbol: String?,
                         action: Selector?,
                         state: NSControl.StateValue = .off,
                         keyEquivalent: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: keyEquivalent)
        item.target = action == nil ? nil : self
        item.state = state
        if let symbol, let image = symbolImage(symbol) {
            item.image = image
        }
        menu.addItem(item)
        return item
    }

    private func addHeader(_ menu: NSMenu, title: String, font: NSFont, color: NSColor) {
        let item = NSMenuItem()
        item.attributedTitle = NSAttributedString(string: title, attributes: [
            .font: font,
            .foregroundColor: color,
        ])
        item.isEnabled = false
        menu.addItem(item)
    }

    private func populateMenu(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.autoenablesItems = false

        // Status header
        let statusTitle: String
        if !keepAwakeEnabled {
            statusTitle = "Paused"
        } else {
            statusTitle = assertionHeld ? "Keeping Mac Awake" : "Allowing Sleep"
        }
        addHeader(menu, title: statusTitle,
                  font: .systemFont(ofSize: 13, weight: .semibold), color: .labelColor)
        addHeader(menu, title: statusDetailText(),
                  font: .systemFont(ofSize: 11, weight: .regular), color: .secondaryLabelColor)
        menu.addItem(.separator())

        addItem(menu, title: "Keep Awake", symbol: "sun.max",
                action: #selector(toggleKeepAwake(_:)), state: keepAwakeEnabled ? .on : .off)

        menu.addItem(.separator())

        // Lid-closed mode: installing the privileged helper needs a password once;
        // after that, toggling Lid-Closed Mode on/off is instant and password-free.
        if helperDaemonInstalled() {
            addItem(menu, title: "Lid-Closed Mode", symbol: "laptopcomputer",
                    action: #selector(toggleLidClosedMode(_:)), state: lidClosedModeEnabled ? .on : .off)
            addItem(menu, title: "Remove Lid-Closed Mode Helper…", symbol: "trash",
                    action: #selector(uninstallHelperAction(_:)))
        } else {
            addItem(menu, title: "Enable Lid-Closed Mode…", symbol: "laptopcomputer",
                    action: #selector(installHelperAction(_:)))
        }

        addItem(menu, title: "Start at Login", symbol: "rectangle.portrait.and.arrow.right",
                action: #selector(toggleLaunchAtLogin(_:)), state: launchAtLoginEnabled ? .on : .off)

        menu.addItem(.separator())

        addItem(menu, title: "About WideAwake", symbol: "info.circle", action: #selector(showAbout(_:)))
        addItem(menu, title: "Quit WideAwake", symbol: nil, action: #selector(quitApp(_:)), keyEquivalent: "q")

        updateIcon()
    }

    @objc private func showAbout(_ sender: Any?) {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.1"
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        let credits = NSMutableAttributedString(
            string: "Keeps your Mac awake while an external display is connected.\n\n",
            attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph]
        )
        credits.append(NSAttributedString(
            string: "Icons: Lucide (lucide.dev), ISC License\nOpen source under the MIT License",
            attributes: [.font: NSFont.systemFont(ofSize: 10), .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: paragraph]
        ))
        NSApp.activate(ignoringOtherApps: true)
        NSApp.orderFrontStandardAboutPanel(options: [
            .applicationName: "WideAwake",
            .applicationVersion: version,
            .credits: credits,
        ])
    }

    // MARK: - Privileged helper install/uninstall (native password prompt, no Terminal needed)

    private let helperLabel = "com.user.wideawake.helper"
    private let helperSupportDir = "/Library/Application Support/WideAwake"
    // Installed helper script. It is named "WideAwake" (not helper.sh) so macOS
    // lists the background item as "WideAwake" instead of "bash"/"helper.sh".
    private let helperInstallPath = "/Library/Application Support/WideAwake/WideAwake"
    private let helperPlistPath = "/Library/LaunchDaemons/com.user.wideawake.helper.plist"

    private var helperStagingDir: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/WideAwake", isDirectory: true)
    }

    private func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    // Copies the bundled helper script to a user-owned staging file and applies
    // WideAwake's icon to it. macOS shows a background daemon using the icon of
    // its executable; the installed helper is a bare script, so without this it
    // would get the generic "exec" icon. The icon is stored in extended
    // attributes (which can't live inside the signed app bundle) and is
    // preserved when the privileged install copies the staged file into place.
    private func stageHelperScript(resourcesPath: String) -> String? {
        let source = "\(resourcesPath)/helper.sh"
        guard FileManager.default.fileExists(atPath: source) else { return nil }
        do {
            try FileManager.default.createDirectory(at: helperStagingDir, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            let staged = helperStagingDir.appendingPathComponent("WideAwake")
            try? FileManager.default.removeItem(at: staged)
            try FileManager.default.copyItem(atPath: source, toPath: staged.path)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: staged.path)
            if let icon = NSImage(contentsOfFile: "\(resourcesPath)/AppIcon.icns") {
                NSWorkspace.shared.setIcon(icon, forFile: staged.path, options: [])
            }
            return staged.path
        } catch {
            print("Failed to stage helper script: \(error)")
            return nil
        }
    }

    // Escapes a value so it can be embedded inside an AppleScript string literal.
    private func appleScriptStringLiteral(_ value: String) -> String {
        let escaped = value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }

    // Runs a privileged shell command through in-process NSAppleScript so the
    // password prompt is attributed to WideAwake (not "osascript") and uses the
    // app icon.
    private func runPrivilegedCommand(_ command: String, successMessage: String, failureTitle: String) -> Bool {
        NSApp.activate(ignoringOtherApps: true)

        let source = "do shell script \(appleScriptStringLiteral(command)) with administrator privileges"
        guard let script = NSAppleScript(source: source) else {
            showError(title: failureTitle, message: "Could not prepare the administrator request.")
            return false
        }
        var errorInfo: NSDictionary?
        script.executeAndReturnError(&errorInfo)

        if let errorInfo {
            let number = (errorInfo[NSAppleScript.errorNumber] as? Int) ?? 0
            let message = (errorInfo[NSAppleScript.errorMessage] as? String) ?? "Unknown error"
            // -128 = user cancelled the password prompt
            if number != -128 {
                showError(title: failureTitle, message: message)
            }
            return false
        }
        print(successMessage)
        return true
    }

    private func showError(title: String, message: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    private func confirm(title: String, message: String, confirmTitle: String) -> Bool {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: confirmTitle)
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    @objc private func installHelperAction(_ sender: Any?) {
        guard let resourcesPath = Bundle.main.resourcePath else {
            showError(title: "Could not enable Lid-Closed Mode", message: "The app's resources folder could not be located.")
            return
        }
        let plistSrc = "\(resourcesPath)/com.user.wideawake.helper.plist"
        guard let stagedScript = stageHelperScript(resourcesPath: resourcesPath),
              let plistData = FileManager.default.contents(atPath: plistSrc) else {
            showError(title: "Could not enable Lid-Closed Mode", message: "The helper files are missing from the app bundle. Please reinstall WideAwake.")
            return
        }

        let confirmed = confirm(
            title: "Enable Lid-Closed Mode?",
            message: """
            WideAwake needs administrator access to keep your Mac awake with the lid closed.

            macOS normally sleeps a Mac on battery when the lid closes. WideAwake installs a small background helper that disables that sleep while an external display is connected.

            After this one-time setup, you can turn Lid-Closed Mode on or off from this menu without a password, or remove the helper at any time with “Remove Lid-Closed Mode Helper…”.

            You’ll be asked for your Mac password on the next screen.
            """,
            confirmTitle: "Continue"
        )
        guard confirmed else { return }

        let plistBase64 = plistData.base64EncodedString()
        // No temporary script in /tmp: the whole privileged command is passed
        // directly to the authorization prompt and executed as root. The plist is
        // piped through base64 so nothing needs to be staged in a world-writable
        // location.
        let command = [
            "set -e",
            "mkdir -p \(shellQuote(helperSupportDir))",
            "cp \(shellQuote(stagedScript)) \(shellQuote(helperInstallPath))",
            "chmod 755 \(shellQuote(helperInstallPath))",
            "chown root:wheel \(shellQuote(helperInstallPath))",
            "printf '%s' \(shellQuote(plistBase64)) | /usr/bin/base64 -D > \(shellQuote(helperPlistPath))",
            "chown root:wheel \(shellQuote(helperPlistPath))",
            "chmod 644 \(shellQuote(helperPlistPath))",
            "launchctl bootout system/\(helperLabel) 2>/dev/null || true",
            "launchctl bootstrap system \(shellQuote(helperPlistPath))",
            "echo OK",
        ].joined(separator: "; ")

        if runPrivilegedCommand(command, successMessage: "Helper daemon installed", failureTitle: "Could not enable Lid-Closed Mode") {
            lidClosedModeEnabled = true
            // Re-assert the current awake state so the freshly started helper picks it up immediately.
            applyPolicy()
            syncHelperState()
        }
        try? FileManager.default.removeItem(at: helperStagingDir)
        rebuildMenu()
    }

    @objc private func uninstallHelperAction(_ sender: Any?) {
        let confirmed = confirm(
            title: "Remove Lid-Closed Mode Helper?",
            message: """
            This removes the background helper and restores normal sleep when the lid is closed on battery.

            You’ll be asked for your Mac password on the next screen.
            """,
            confirmTitle: "Remove"
        )
        guard confirmed else { return }

        let command = [
            "launchctl bootout system/\(helperLabel) 2>/dev/null || true",
            "rm -f \(shellQuote(helperPlistPath))",
            "rm -f \(shellQuote(helperInstallPath))",
            "rmdir \(shellQuote(helperSupportDir)) 2>/dev/null || true",
            "rm -f /var/log/wideawake-helper.log /var/log/wideawake-helper.err",
            "/usr/bin/pmset -a disablesleep 0",
            "echo OK",
        ].joined(separator: "; ")

        if runPrivilegedCommand(command, successMessage: "Helper daemon uninstalled", failureTitle: "Could not remove Lid-Closed Mode Helper") {
            lidClosedModeEnabled = false
            writeState(false)
        }
        try? FileManager.default.removeItem(at: helperStagingDir)
        rebuildMenu()
    }

    // MARK: - Actions

    // Password-free toggle once the helper is installed: just tells the helper
    // whether it may disable lid-closed sleep.
    @objc private func toggleLidClosedMode(_ sender: Any?) {
        lidClosedModeEnabled.toggle()
        syncHelperState()
        rebuildMenu()
    }

    @objc private func toggleKeepAwake(_ sender: Any?) {
        keepAwakeEnabled.toggle()
        applyPolicy()
        rebuildMenu()
    }

    @objc private func quitApp(_ sender: Any?) {
        timer?.invalidate()
        releaseAssertion()
        try? FileManager.default.removeItem(atPath: pidfilePath)
        NSApp.terminate(nil)
    }

    // MARK: - Policy

    private func applyPolicy() {
        if keepAwakeEnabled && externalConnected {
            holdAssertion()
        } else {
            releaseAssertion()
        }
    }

    private func startPolling() {
        externalConnected = externalDisplayConnected()
        applyPolicy()
        rebuildMenu()

        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.externalConnected = self.externalDisplayConnected()
            self.applyPolicy()
            self.updateIcon()
        }
    }

    private func installSignalHandlers() {
        for sig in [SIGTERM, SIGINT, SIGHUP] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler { [weak self] in
                self?.timer?.invalidate()
                self?.releaseAssertion()
                try? FileManager.default.removeItem(atPath: pidfilePath)
                exit(0)
            }
            source.resume()
            signalSources.append(source)
        }
    }

    override init() {
        super.init()
        statusItem.menu = menu
        menu.delegate = self
        installSignalHandlers()
        ensureLaunchAtLogin()
        startPolling()
    }
}

let controller = Controller()
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
app.run()
