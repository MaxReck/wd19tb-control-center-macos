import Foundation

/// Runs user-space automations on WD19TB dock connect/disconnect and Ethernet link changes,
/// plus manages the user-level Login Item (`LaunchAgent`) for WD19TB Control Center.app.
public final class DockAutomationEngine: @unchecked Sendable {
    private let audioNet: AudioNetworkUndockService
    private var lastDockConnected: Bool?
    private var lastDockEthernetActive: Bool = false
    private var wifiDisabledByAutomation: Bool = false

    public static let launchAgentLabel = "com.local.wd19tb-control-center"
    public static var launchAgentURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(launchAgentLabel).plist")
    }

    public init(audioNet: AudioNetworkUndockService) {
        self.audioNet = audioNet
    }

    public func handleDockConnectionTransition(
        connected: Bool,
        config: AutomationConfig,
        setCaffeine: @escaping (Bool) -> Void,
        log: @escaping (String) -> Void
    ) {
        if let prev = lastDockConnected, prev == connected {
            return
        }
        let isInitial = (lastDockConnected == nil)
        lastDockConnected = connected
        guard !isInitial else { return }

        if connected {
            log("Automation: WD19TB dock connected")
            if config.autoAudioSwitch {
                if !config.dockAudioOutputUID.isEmpty,
                   audioNet.setDefaultAudioDevice(uid: config.dockAudioOutputUID, isInput: false) {
                    log("Automation: Switched output audio to dock profile")
                }
                if !config.dockAudioInputUID.isEmpty,
                   audioNet.setDefaultAudioDevice(uid: config.dockAudioInputUID, isInput: true) {
                    log("Automation: Switched input audio to dock profile")
                }
            }
            if config.autoCaffeineWhenDocked {
                setCaffeine(true)
                log("Automation: Enabled Keep-Awake (Caffeine) while docked")
            }
            if !config.onDockShortcut.isEmpty {
                runShortcut(config.onDockShortcut)
                log("Automation: Ran Shortcut '\(config.onDockShortcut)'")
            }
            if !config.onDockCommand.isEmpty {
                runShell(config.onDockCommand)
                log("Automation: Ran on-dock shell command")
            }
        } else {
            log("Automation: WD19TB dock disconnected")
            if config.autoAudioSwitch {
                if !config.undockAudioOutputUID.isEmpty,
                   audioNet.setDefaultAudioDevice(uid: config.undockAudioOutputUID, isInput: false) {
                    log("Automation: Restored portable output audio")
                }
                if !config.undockAudioInputUID.isEmpty,
                   audioNet.setDefaultAudioDevice(uid: config.undockAudioInputUID, isInput: true) {
                    log("Automation: Restored portable input audio")
                }
            }
            if config.autoCaffeineWhenDocked {
                setCaffeine(false)
                log("Automation: Disabled Keep-Awake (Caffeine) on undock")
            }
            if wifiDisabledByAutomation {
                _ = audioNet.setWiFiPower(enabled: true)
                wifiDisabledByAutomation = false
                log("Automation: Re-enabled Wi-Fi on undock")
            }
            if !config.onUndockShortcut.isEmpty {
                runShortcut(config.onUndockShortcut)
                log("Automation: Ran Shortcut '\(config.onUndockShortcut)'")
            }
            if !config.onUndockCommand.isEmpty {
                runShell(config.onUndockCommand)
                log("Automation: Ran on-undock shell command")
            }
        }
    }

    public func handleEthernetLinkState(
        interfaces: [EthernetInterfaceInfo],
        config: AutomationConfig,
        log: @escaping (String) -> Void
    ) {
        let anyActive = interfaces.contains { $0.linkActive }
        guard anyActive != lastDockEthernetActive else { return }
        lastDockEthernetActive = anyActive

        guard config.autoDisableWiFiOnDockEthernet else { return }
        if anyActive {
            let res = audioNet.setWiFiPower(enabled: false)
            if res.ok {
                wifiDisabledByAutomation = true
                log("Automation: Dock Ethernet active — disabled Wi-Fi")
            } else {
                log("Automation: Could not disable Wi-Fi (\(res.message))")
            }
        } else if wifiDisabledByAutomation {
            let res = audioNet.setWiFiPower(enabled: true)
            wifiDisabledByAutomation = false
            log(res.ok ? "Automation: Dock Ethernet inactive — re-enabled Wi-Fi" : "Automation: Wi-Fi re-enable failed (\(res.message))")
        }
    }

    public func runShortcut(_ name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
        proc.arguments = ["run", trimmed]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try? proc.run()
    }

    public func runShell(_ cmd: String) {
        let trimmed = cmd.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/zsh")
        proc.arguments = ["-lc", trimmed]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try? proc.run()
    }

    // MARK: - Launch at Login (User LaunchAgent)

    public static func isLaunchAtLoginEnabled() -> Bool {
        FileManager.default.fileExists(atPath: launchAgentURL.path)
    }

    public static func setLaunchAtLogin(enabled: Bool, appPath: String = "/Applications/WD19TB Control Center.app/Contents/MacOS/WD19TBControlCenter") throws {
        let fm = FileManager.default
        if enabled {
            let dir = launchAgentURL.deletingLastPathComponent()
            if !fm.fileExists(atPath: dir.path) {
                try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            }
            let plist: [String: Any] = [
                "Label": launchAgentLabel,
                "ProgramArguments": [appPath],
                "RunAtLoad": true,
                "KeepAlive": false
            ]
            let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            try data.write(to: launchAgentURL, options: .atomic)
        } else if fm.fileExists(atPath: launchAgentURL.path) {
            try fm.removeItem(at: launchAgentURL)
        }
    }
}
