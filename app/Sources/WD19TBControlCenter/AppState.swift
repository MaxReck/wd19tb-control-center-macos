import AppKit
import Foundation
import Observation
import SwiftUI
import WD19TBKit

public enum ControlSection: String, CaseIterable, Identifiable {
    case overview = "Overview"
    case powerButton = "Power Button"
    case powerTelemetry = "Power & PD"
    case displays = "Displays"
    case portsAudioNet = "Ports, Audio & LAN"
    case automationsFirmware = "Automations & FW"

    public var id: String { rawValue }

    public var sfSymbol: String {
        switch self {
        case .overview: return "dock.rectangle"
        case .powerButton: return "power.circle.fill"
        case .powerTelemetry: return "bolt.fill"
        case .displays: return "display.2"
        case .portsAudioNet: return "cable.connector.horizontal"
        case .automationsFirmware: return "gearshape.2.fill"
        }
    }
}

@Observable
@MainActor
public final class AppState {
    // Navigation & UI status
    public var selectedSection: ControlSection = .overview
    public var statusBanner: String?
    public var statusBannerIsError: Bool = false
    public var launchAtLogin: Bool = DockAutomationEngine.isLaunchAtLoginEnabled()

    // Configuration
    public var config: DockConfig = DockConfig.load()

    // Daemon & Live Button State
    public var daemonConnected: Bool = false
    public var daemonSnapshot: DaemonSnapshot?
    public var isButtonPressed: Bool = false
    public var liveHeldMs: Int = 0
    public var lastReg75: String = "0x80000003"
    public var testMode: Bool = false
    public var caffeineActive: Bool = false
    public var events: [DaemonEvent] = []

    // Hardware Telemetry
    public var ecInfo: DockECInfo?
    public var hostPower: HostPowerTelemetry = HostPowerTelemetry()
    public var powerHistory: [PowerSample] = []
    public var thunderbolt: ThunderboltLinkInfo = ThunderboltLinkInfo()
    public var usbTree: [USBDeviceNode] = []
    public var dockVolumes: [DockVolumeInfo] = []
    public var displays: [ExternalDisplayInfo] = []
    public var isScanningDisplays: Bool = false
    public var audioDevices: [AudioDeviceInfo] = []
    public var ethernetInterfaces: [EthernetInterfaceInfo] = []

    // LVFS Update Check
    public var lvfsResult: LVFSCheckResult?
    public var isCheckingLVFS: Bool = false

    // Services
    private let ecService = DockECService()
    private let hostService = HostTelemetryService()
    private let ddcService = DDCDisplayService()
    private let audioNetService = AudioNetworkUndockService()
    private let automationEngine: DockAutomationEngine
    private let lvfsChecker = LVFSUpdateChecker()
    private var ipcClient: DaemonIPCClient?

    // Timers & Debouncers
    private var fastTimer: Task<Void, Never>?
    private var slowTimer: Task<Void, Never>?
    private var holdTimer: Task<Void, Never>?
    private var buttonDownDate: Date?
    private var ddcDebounceTasks: [String: Task<Void, Never>] = [:]
    private var bannerClearTask: Task<Void, Never>?

    public var isDockConnected: Bool {
        (daemonSnapshot?.dockConnected ?? false) || (ecInfo != nil) || thunderbolt.connected
    }

    public var dockName: String {
        ecInfo?.marketingName ?? (thunderbolt.connected ? thunderbolt.deviceName : "Dell WD19TB")
    }

    public var menuBarWattsText: String {
        guard config.automations.showWattageInMenuBar, hostPower.liveSystemPowerW > 0.1 else { return "" }
        return String(format: "%.0fW", hostPower.liveSystemPowerW)
    }

    public var totalDockUSBDevices: Int {
        func countLeaves(_ nodes: [USBDeviceNode]) -> Int {
            nodes.reduce(0) { acc, n in
                acc + (n.isHub ? 0 : 1) + countLeaves(n.children)
            }
        }
        return countLeaves(usbTree)
    }

    public var totalDockUSBAllocatedMa: Int {
        func sumMa(_ nodes: [USBDeviceNode]) -> Int {
            nodes.reduce(0) { acc, n in
                acc + n.allocatedMilliamps + sumMa(n.children)
            }
        }
        return sumMa(usbTree)
    }

    public var totalDockUSBAllocatedWatts: Double {
        Double(totalDockUSBAllocatedMa) * 5.0 / 1000.0
    }

    public init() {
        self.automationEngine = DockAutomationEngine(audioNet: audioNetService)
        setupIPC()
        setupWorkspaceObservers()
        startPolling()
    }

    private func setupWorkspaceObservers() {
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.screensDidWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(2))
                self?.refreshDisplays(probeDDC: true)
            }
        }
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(1))
                self?.refreshDisplays(probeDDC: true)
            }
        }
    }

    // MARK: - Lifecycle & Polling

    private func setupIPC() {
        let client = DaemonIPCClient { [weak self] msg in
            Task { @MainActor [weak self] in
                self?.handleIPCMessage(msg)
            }
        }
        self.ipcClient = client
        client.start()
    }

    private func startPolling() {
        // Immediate initial scan
        Task {
            await refreshFastTelemetry()
            await refreshSlowTelemetry(includeThunderbolt: true)
            refreshDisplays(probeDDC: true)
        }

        // Fast 1.5s loop: Real-time AppleSMC Power + Dock USB topology/power + Ethernet
        fastTimer = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(1500))
                await self?.refreshFastTelemetry()
            }
        }

        // Slow 10s loop: EC + USB + Audio + Volumes
        slowTimer = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(10))
                await self?.refreshSlowTelemetry(includeThunderbolt: false)
            }
        }
    }

    public func refreshAll() {
        ipcClient?.requestSnapshot()
        Task {
            await refreshFastTelemetry()
            await refreshSlowTelemetry(includeThunderbolt: true)
            refreshDisplays(probeDDC: true)
        }
    }

    private func refreshFastTelemetry() async {
        let hSvc = hostService
        let anSvc = audioNetService
        let (pwr, usb, eths) = await Task.detached(priority: .utility) {
            (hSvc.readPowerTelemetry(), hSvc.readDockUSBTree(), anSvc.readDockEthernetInterfaces())
        }.value

        self.hostPower = pwr
        self.usbTree = usb
        self.ethernetInterfaces = eths

        let sample = PowerSample(
            timestamp: Date(),
            systemPowerWatts: pwr.liveSystemPowerW,
            batteryWatts: pwr.liveBatteryPowerW,
            voltageV: pwr.liveVoltageV
        )
        self.powerHistory.append(sample)
        if self.powerHistory.count > 90 {
            self.powerHistory.removeFirst(self.powerHistory.count - 90)
        }

        automationEngine.handleEthernetLinkState(interfaces: eths, config: config.automations) { [weak self] msg in
            Task { @MainActor [weak self] in
                self?.appendLocalEvent(kind: "automation", detail: msg)
            }
        }
    }

    private func refreshSlowTelemetry(includeThunderbolt: Bool) async {
        let ecSvc = ecService
        let hSvc = hostService
        let anSvc = audioNetService
        let (ec, usb, vols, audio, tbt) = await Task.detached(priority: .utility) {
            (
                ecSvc.readECInfo(),
                hSvc.readDockUSBTree(),
                anSvc.listDockMountedVolumes(),
                anSvc.listAudioDevices(),
                includeThunderbolt ? hSvc.readThunderboltInfo() : nil
            )
        }.value

        self.ecInfo = ec
        self.usbTree = usb
        self.dockVolumes = vols
        self.audioDevices = audio
        if let tbt { self.thunderbolt = tbt }

        automationEngine.handleDockConnectionTransition(
            connected: isDockConnected,
            config: config.automations,
            setCaffeine: { [weak self] en in self?.setCaffeine(en) },
            log: { [weak self] msg in
                Task { @MainActor [weak self] in
                    self?.appendLocalEvent(kind: "automation", detail: msg)
                }
            }
        )
    }

    public func refreshDisplays(probeDDC: Bool = true) {
        isScanningDisplays = true
        ddcService.scanDisplays(probeDDC: probeDDC) { [weak self] list in
            Task { @MainActor [weak self] in
                self?.displays = list
                self?.isScanningDisplays = false
            }
        }
    }

    // MARK: - IPC Handling

    private func handleIPCMessage(_ msg: DaemonIPCMessage) {
        switch msg {
        case .connectionState(let connected):
            self.daemonConnected = connected
            if !connected {
                self.isButtonPressed = false
                self.testMode = false
            }
        case .snapshot(let snap):
            self.daemonConnected = true
            self.daemonSnapshot = snap
            self.isButtonPressed = snap.buttonPressed
            self.testMode = snap.testMode
            self.caffeineActive = snap.caffeineActive
            if let hostPort = snap.ports.first(where: { $0.addr == 1 }) ?? snap.ports.first {
                self.lastReg75 = hostPort.reg75
            }
            if !snap.recentEvents.isEmpty {
                self.events = snap.recentEvents.reversed()
            }
        case .button(let pressed, let heldMs, let reg75, let ts):
            self.isButtonPressed = pressed
            self.lastReg75 = reg75
            if pressed {
                self.buttonDownDate = Date()
                self.liveHeldMs = 0
                startHoldTimer()
                prependEvent(DaemonEvent(ts: ts, kind: "button_down", detail: "Power button pressed (\(reg75))", heldMs: 0))
            } else {
                stopHoldTimer()
                self.liveHeldMs = heldMs
                prependEvent(DaemonEvent(ts: ts, kind: "button_up", detail: "Power button released", heldMs: heldMs))
            }
        case .gesture(let gesture, let action, let heldMs, let isTest, let ts):
            let suffix = isTest ? " [TEST MODE]" : ""
            prependEvent(DaemonEvent(ts: ts, kind: "gesture", detail: "\(gesture) → \(action)\(suffix)", heldMs: heldMs))
        case .dock(let connected, let ts):
            prependEvent(DaemonEvent(ts: ts, kind: "dock", detail: connected ? "Dock connected" : "Dock disconnected", heldMs: 0))
            Task {
                await refreshSlowTelemetry(includeThunderbolt: true)
                refreshDisplays(probeDDC: true)
            }
        }
    }

    private func startHoldTimer() {
        holdTimer?.cancel()
        holdTimer = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(40))
                guard let self, self.isButtonPressed, let down = self.buttonDownDate else { break }
                self.liveHeldMs = Int(Date().timeIntervalSince(down) * 1000)
            }
        }
    }

    private func stopHoldTimer() {
        holdTimer?.cancel()
        holdTimer = nil
        buttonDownDate = nil
    }

    private func prependEvent(_ ev: DaemonEvent) {
        events.insert(ev, at: 0)
        if events.count > 100 {
            events.removeLast(events.count - 100)
        }
    }

    private func appendLocalEvent(kind: String, detail: String) {
        prependEvent(DaemonEvent(ts: Date().timeIntervalSince1970, kind: kind, detail: detail, heldMs: 0))
    }

    // MARK: - User Actions & Config Persistence

    public func saveConfig() {
        do {
            try config.save()
            ipcClient?.sendReload()
            showBanner("Settings saved & applied to daemon")
        } catch {
            showBanner("Could not save config (\(error.localizedDescription)). Run sudo install.sh once to set permissions.", isError: true)
        }
    }

    public func setTestMode(_ enabled: Bool) {
        testMode = enabled
        ipcClient?.setTestMode(enabled)
    }

    public func setCaffeine(_ enabled: Bool) {
        caffeineActive = enabled
        ipcClient?.setCaffeine(enabled)
    }

    public func triggerDaemonAction(_ action: ButtonActionType) {
        if daemonConnected {
            ipcClient?.triggerAction(action)
        } else {
            // Fallback for basic local display/audio actions when daemon isn't running yet
            switch action {
            case .displaySleep:
                runDetached("/usr/bin/pmset", args: ["displaysleepnow"])
            case .wakeDisplays:
                runDetached("/usr/bin/caffeinate", args: ["-u", "-t", "2"])
            case .systemSleep:
                runDetached("/usr/bin/pmset", args: ["sleepnow"])
            default:
                showBanner("Daemon not connected — run sudo install.sh first", isError: true)
            }
        }
    }

    public func testCustomShortcut(_ name: String) {
        guard !name.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        automationEngine.runShortcut(name)
        showBanner("Triggered Shortcut '\(name)'")
    }

    public func testCustomShell(_ cmd: String) {
        guard !cmd.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        automationEngine.runShell(cmd)
        showBanner("Executed shell command")
    }

    // MARK: - Display DDC/CI Controls

    public func setDisplayBrightness(displayID: UInt32, value: Int) {
        if let idx = displays.firstIndex(where: { $0.id == displayID }) {
            displays[idx].brightness = value
        }
        let key = "b-\(displayID)"
        ddcDebounceTasks[key]?.cancel()
        ddcDebounceTasks[key] = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(70))
            guard !Task.isCancelled, let self else { return }
            self.ddcService.setBrightness(displayID: displayID, value: value)
        }
    }

    public func setDisplayContrast(displayID: UInt32, value: Int) {
        if let idx = displays.firstIndex(where: { $0.id == displayID }) {
            displays[idx].contrast = value
        }
        let key = "c-\(displayID)"
        ddcDebounceTasks[key]?.cancel()
        ddcDebounceTasks[key] = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(70))
            guard !Task.isCancelled, let self else { return }
            self.ddcService.setContrast(displayID: displayID, value: value)
        }
    }

    public func setDisplayInput(displayID: UInt32, input: MonitorInputSource) {
        if let idx = displays.firstIndex(where: { $0.id == displayID }) {
            displays[idx].inputSource = input.rawValue
        }
        ddcService.setInputSource(displayID: displayID, input: input) { [weak self] ok in
            Task { @MainActor [weak self] in
                self?.showBanner(ok ? "Switched input to \(input.label)" : "Monitor did not acknowledge input switch", isError: !ok)
            }
        }
    }

    public func standbyMonitor(displayID: UInt32) {
        ddcService.setMonitorStandby(displayID: displayID) { [weak self] ok in
            Task { @MainActor [weak self] in
                self?.showBanner(ok ? "Sent DDC standby to monitor" : "Monitor did not acknowledge standby", isError: !ok)
            }
        }
    }

    // MARK: - Audio, Ethernet & Safe Undock

    public func setDefaultAudio(device: AudioDeviceInfo, isInput: Bool) {
        _ = audioNetService.setDefaultAudioDevice(id: device.id, isInput: isInput)
        Task {
            await refreshSlowTelemetry(includeThunderbolt: false)
        }
    }

    public func setAudioVolume(device: AudioDeviceInfo, isInput: Bool, volume: Float) {
        if let idx = audioDevices.firstIndex(where: { $0.id == device.id }) {
            audioDevices[idx].volume = volume
        }
        audioNetService.setVolume(deviceID: device.id, isInput: isInput, volume: volume)
    }

    public func toggleAudioMute(device: AudioDeviceInfo, isInput: Bool) {
        let next = !device.isMuted
        if let idx = audioDevices.firstIndex(where: { $0.id == device.id }) {
            audioDevices[idx].isMuted = next
        }
        audioNetService.setMuted(deviceID: device.id, isInput: isInput, muted: next)
    }

    public func renewDHCP(bsdName: String) {
        let svc = audioNetService
        Task {
            let res = await Task.detached { svc.renewDHCP(bsdName: bsdName) }.value
            showBanner(res.message, isError: !res.ok)
            await refreshFastTelemetry()
        }
    }

    public func safeUndock() {
        let svc = audioNetService
        Task {
            let res = await Task.detached { svc.ejectAllDockVolumes() }.value
            if !res.errors.isEmpty {
                showBanner("Could not eject: \(res.errors.joined(separator: "; "))", isError: true)
            } else if res.ejectedCount > 0 {
                showBanner("Ejected \(res.ejectedCount) dock volume(s) — safe to unplug!")
            } else {
                showBanner("No mounted USB drives on dock — safe to unplug!")
            }
            await refreshSlowTelemetry(includeThunderbolt: false)
        }
    }

    public func setLaunchAtLogin(_ enabled: Bool) {
        do {
            try DockAutomationEngine.setLaunchAtLogin(enabled: enabled)
            launchAtLogin = enabled
            showBanner(enabled ? "Enabled Launch at Login" : "Disabled Launch at Login")
        } catch {
            showBanner("Launch at Login update failed: \(error.localizedDescription)", isError: true)
        }
    }

    public func checkLVFSUpdates() {
        guard !isCheckingLVFS else { return }
        isCheckingLVFS = true
        let ecVer: String = ecInfo.flatMap { $0.components.first(where: { $0.rawType == 0 }) }?.version ?? "01.01.00.16"
        Task {
            let res = await lvfsChecker.checkLatestWD19TBFirmware(installedECVersion: ecVer)
            self.lvfsResult = res
            self.isCheckingLVFS = false
        }
    }

    public func openDaemonLog() {
        let url = URL(fileURLWithPath: "/var/log/wd19tb-powerbutton.log")
        NSWorkspace.shared.open(url)
    }

    public func showBanner(_ text: String, isError: Bool = false) {
        statusBanner = text
        statusBannerIsError = isError
        bannerClearTask?.cancel()
        bannerClearTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            self?.statusBanner = nil
        }
    }

    private func runDetached(_ path: String, args: [String]) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: path)
        proc.arguments = args
        try? proc.run()
    }
}
