import Foundation

// MARK: - Shared Configuration (mirrors daemon/wd19tb_config.c)

public enum ButtonActionType: String, Codable, CaseIterable, Identifiable, Sendable {
    case lockAndDisplaySleep = "lock_and_display_sleep"
    case displaySleep = "display_sleep"
    case wakeDisplays = "wake_displays"
    case lockScreen = "lock_screen"
    case systemSleep = "system_sleep"
    case toggleMute = "toggle_mute"
    case toggleCaffeine = "toggle_caffeine"
    case shortcut = "shortcut"
    case shellCommand = "shell_command"
    case none = "none"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .lockAndDisplaySleep: return "Lock Screen & Sleep Displays"
        case .displaySleep: return "Sleep Displays Only"
        case .wakeDisplays: return "Wake Displays"
        case .lockScreen: return "Lock Screen Only"
        case .systemSleep: return "Full System Sleep"
        case .toggleMute: return "Toggle Audio Mute"
        case .toggleCaffeine: return "Toggle Keep-Awake (Caffeine)"
        case .shortcut: return "Run macOS Shortcut"
        case .shellCommand: return "Run Shell Command"
        case .none: return "Do Nothing"
        }
    }

    public var sfSymbol: String {
        switch self {
        case .lockAndDisplaySleep: return "lock.display"
        case .displaySleep: return "display.trianglebadge.exclamationmark"
        case .wakeDisplays: return "sun.max.fill"
        case .lockScreen: return "lock.fill"
        case .systemSleep: return "moon.zzz.fill"
        case .toggleMute: return "speaker.slash.fill"
        case .toggleCaffeine: return "cup.and.saucer.fill"
        case .shortcut: return "square.stack.3d.up.fill"
        case .shellCommand: return "terminal.fill"
        case .none: return "nosign"
        }
    }

    public static var awakeOptions: [ButtonActionType] {
        [.lockAndDisplaySleep, .displaySleep, .lockScreen, .systemSleep, .toggleMute, .toggleCaffeine, .shortcut, .shellCommand, .none]
    }

    public static var asleepOptions: [ButtonActionType] {
        [.wakeDisplays, .shortcut, .shellCommand, .none]
    }

    public static var doublePressOptions: [ButtonActionType] {
        [.toggleMute, .toggleCaffeine, .lockScreen, .displaySleep, .lockAndDisplaySleep, .systemSleep, .shortcut, .shellCommand, .none]
    }

    public static var longPressOptions: [ButtonActionType] {
        [.systemSleep, .lockAndDisplaySleep, .lockScreen, .toggleCaffeine, .toggleMute, .shortcut, .shellCommand, .none]
    }
}

public struct CustomActionMap: Codable, Equatable, Sendable {
    public var shortPressAwake: String
    public var shortPressAsleep: String
    public var doublePress: String
    public var longPress: String

    enum CodingKeys: String, CodingKey {
        case shortPressAwake = "short_press_awake"
        case shortPressAsleep = "short_press_asleep"
        case doublePress = "double_press"
        case longPress = "long_press"
    }

    public init(shortPressAwake: String = "", shortPressAsleep: String = "", doublePress: String = "", longPress: String = "") {
        self.shortPressAwake = shortPressAwake
        self.shortPressAsleep = shortPressAsleep
        self.doublePress = doublePress
        self.longPress = longPress
    }
}

public struct ButtonConfig: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var shortPressAwake: ButtonActionType
    public var shortPressAsleep: ButtonActionType
    public var doublePressEnabled: Bool
    public var doublePressAction: ButtonActionType
    public var doublePressWindowMs: Int
    public var longPressEnabled: Bool
    public var longPressAction: ButtonActionType
    public var longPressMs: Int
    public var cooldownMs: Int
    public var customCommands: CustomActionMap
    public var customShortcuts: CustomActionMap

    enum CodingKeys: String, CodingKey {
        case enabled
        case shortPressAwake = "short_press_awake"
        case shortPressAsleep = "short_press_asleep"
        case doublePressEnabled = "double_press_enabled"
        case doublePressAction = "double_press_action"
        case doublePressWindowMs = "double_press_window_ms"
        case longPressEnabled = "long_press_enabled"
        case longPressAction = "long_press_action"
        case longPressMs = "long_press_ms"
        case cooldownMs = "cooldown_ms"
        case customCommands = "custom_commands"
        case customShortcuts = "custom_shortcuts"
    }

    public init(
        enabled: Bool = true,
        shortPressAwake: ButtonActionType = .lockAndDisplaySleep,
        shortPressAsleep: ButtonActionType = .wakeDisplays,
        doublePressEnabled: Bool = false,
        doublePressAction: ButtonActionType = .toggleMute,
        doublePressWindowMs: Int = 380,
        longPressEnabled: Bool = true,
        longPressAction: ButtonActionType = .systemSleep,
        longPressMs: Int = 1200,
        cooldownMs: Int = 500,
        customCommands: CustomActionMap = CustomActionMap(),
        customShortcuts: CustomActionMap = CustomActionMap()
    ) {
        self.enabled = enabled
        self.shortPressAwake = shortPressAwake
        self.shortPressAsleep = shortPressAsleep
        self.doublePressEnabled = doublePressEnabled
        self.doublePressAction = doublePressAction
        self.doublePressWindowMs = doublePressWindowMs
        self.longPressEnabled = longPressEnabled
        self.longPressAction = longPressAction
        self.longPressMs = longPressMs
        self.cooldownMs = cooldownMs
        self.customCommands = customCommands
        self.customShortcuts = customShortcuts
    }
}

public struct AutomationConfig: Codable, Equatable, Sendable {
    public var autoAudioSwitch: Bool
    public var dockAudioOutputUID: String
    public var dockAudioInputUID: String
    public var undockAudioOutputUID: String
    public var undockAudioInputUID: String
    public var autoCaffeineWhenDocked: Bool
    public var autoDisableWiFiOnDockEthernet: Bool
    public var onDockShortcut: String
    public var onUndockShortcut: String
    public var onDockCommand: String
    public var onUndockCommand: String
    public var showWattageInMenuBar: Bool

    enum CodingKeys: String, CodingKey {
        case autoAudioSwitch = "auto_audio_switch"
        case dockAudioOutputUID = "dock_audio_output_uid"
        case dockAudioInputUID = "dock_audio_input_uid"
        case undockAudioOutputUID = "undock_audio_output_uid"
        case undockAudioInputUID = "undock_audio_input_uid"
        case autoCaffeineWhenDocked = "auto_caffeine_when_docked"
        case autoDisableWiFiOnDockEthernet = "auto_disable_wifi_on_dock_ethernet"
        case onDockShortcut = "on_dock_shortcut"
        case onUndockShortcut = "on_undock_shortcut"
        case onDockCommand = "on_dock_command"
        case onUndockCommand = "on_undock_command"
        case showWattageInMenuBar = "show_wattage_in_menu_bar"
    }

    public init(
        autoAudioSwitch: Bool = false,
        dockAudioOutputUID: String = "",
        dockAudioInputUID: String = "",
        undockAudioOutputUID: String = "",
        undockAudioInputUID: String = "",
        autoCaffeineWhenDocked: Bool = false,
        autoDisableWiFiOnDockEthernet: Bool = false,
        onDockShortcut: String = "",
        onUndockShortcut: String = "",
        onDockCommand: String = "",
        onUndockCommand: String = "",
        showWattageInMenuBar: Bool = true
    ) {
        self.autoAudioSwitch = autoAudioSwitch
        self.dockAudioOutputUID = dockAudioOutputUID
        self.dockAudioInputUID = dockAudioInputUID
        self.undockAudioOutputUID = undockAudioOutputUID
        self.undockAudioInputUID = undockAudioInputUID
        self.autoCaffeineWhenDocked = autoCaffeineWhenDocked
        self.autoDisableWiFiOnDockEthernet = autoDisableWiFiOnDockEthernet
        self.onDockShortcut = onDockShortcut
        self.onUndockShortcut = onUndockShortcut
        self.onDockCommand = onDockCommand
        self.onUndockCommand = onUndockCommand
        self.showWattageInMenuBar = showWattageInMenuBar
    }
}

public struct DockConfig: Codable, Equatable, Sendable {
    public var version: Int
    public var button: ButtonConfig
    public var automations: AutomationConfig

    public static let defaultPath = "/Library/Application Support/WD19TBControlCenter/config.json"

    public init(version: Int = 1, button: ButtonConfig = ButtonConfig(), automations: AutomationConfig = AutomationConfig()) {
        self.version = version
        self.button = button
        self.automations = automations
    }

    public static func load(from path: String = defaultPath) -> DockConfig {
        let url = URL(fileURLWithPath: path)
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(DockConfig.self, from: data) else {
            return DockConfig()
        }
        return decoded
    }

    public func save(to path: String = defaultPath) throws {
        let url = URL(fileURLWithPath: path)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(self)
        let dir = url.deletingLastPathComponent()
        if !FileManager.default.fileExists(atPath: dir.path) {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        try data.write(to: url, options: .atomic)
    }
}

// MARK: - Dock Embedded Controller (EC) Telemetry

public struct FirmwareComponent: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let location: String
    public let version: String
    public let rawType: UInt8
    public let subType: UInt8
    public let instance: UInt8

    public init(id: String, name: String, location: String, version: String, rawType: UInt8, subType: UInt8, instance: UInt8) {
        self.id = id
        self.name = name
        self.location = location
        self.version = version
        self.rawType = rawType
        self.subType = subType
        self.instance = instance
    }
}

public struct DockECInfo: Equatable, Sendable {
    public let marketingName: String
    public let serviceTag: String
    public let dockType: UInt8
    public let dockConfiguration: UInt8
    public let powerSupplyWatts: Int
    public let moduleTypeCode: UInt16
    public let moduleTypeName: String
    public let boardId: UInt16
    public let port0Status: UInt16
    public let port1Status: UInt16
    public let packageVersion: String
    public let hub2Version: String
    public let fwUpdateStatus: UInt8
    public let components: [FirmwareComponent]

    public var isThunderboltActive: Bool { (port0Status & 0x0001) != 0 }
    public var isDellCustomMode: Bool { (port0Status & 0x0008) != 0 }
    public var fwUpdateStatusLabel: String {
        switch fwUpdateStatus {
        case 0: return "Update In Progress"
        case 1: return "Up-to-Date / Idle"
        case 2: return "Auth Failed"
        default: return String(format: "Status 0x%02x", fwUpdateStatus)
        }
    }

    public init(
        marketingName: String,
        serviceTag: String,
        dockType: UInt8,
        dockConfiguration: UInt8,
        powerSupplyWatts: Int,
        moduleTypeCode: UInt16,
        moduleTypeName: String,
        boardId: UInt16,
        port0Status: UInt16,
        port1Status: UInt16,
        packageVersion: String,
        hub2Version: String,
        fwUpdateStatus: UInt8,
        components: [FirmwareComponent]
    ) {
        self.marketingName = marketingName
        self.serviceTag = serviceTag
        self.dockType = dockType
        self.dockConfiguration = dockConfiguration
        self.powerSupplyWatts = powerSupplyWatts
        self.moduleTypeCode = moduleTypeCode
        self.moduleTypeName = moduleTypeName
        self.boardId = boardId
        self.port0Status = port0Status
        self.port1Status = port1Status
        self.packageVersion = packageVersion
        self.hub2Version = hub2Version
        self.fwUpdateStatus = fwUpdateStatus
        self.components = components
    }
}

// MARK: - Daemon IPC & TI TPS65988 PD Telemetry

public struct PDOModel: Codable, Equatable, Identifiable, Sendable {
    public let raw: String
    public let voltageMv: Int
    public let currentMa: Int
    public let wattsMw: Int

    public var id: String { "\(raw)-\(voltageMv)-\(currentMa)" }
    public var voltageV: Double { Double(voltageMv) / 1000.0 }
    public var currentA: Double { Double(currentMa) / 1000.0 }
    public var watts: Double { Double(wattsMw) / 1000.0 }

    enum CodingKeys: String, CodingKey {
        case raw
        case voltageMv = "voltage_mv"
        case currentMa = "current_ma"
        case wattsMw = "watts_mw"
    }

    public init(raw: String, voltageMv: Int, currentMa: Int, wattsMw: Int) {
        self.raw = raw
        self.voltageMv = voltageMv
        self.currentMa = currentMa
        self.wattsMw = wattsMw
    }
}

public struct PDPortTelemetry: Codable, Equatable, Identifiable, Sendable {
    public let route: UInt64
    public let addr: UInt64
    public let pid: Int
    public let reg75: String
    public let valid: Bool
    public let chipFw: String
    public let plugPresent: Bool
    public let connState: Int
    public let plugOrientation: Int
    public let portRole: Int
    public let dataRole: Int
    public let vbusStatus: Int
    public let powerStatus: String
    public let dpConfigured: Bool
    public let dpHpdHigh: Bool
    public let dpRawHex: String
    public let dockMaxWatts: Int
    public let activePdo: PDOModel
    public let pdos: [PDOModel]

    public var id: String { "r\(route)-a\(addr)" }
    public var portTitle: String {
        addr == 1 ? "Host Cable Port (Upstream USB-C / TBT)" : "Rear Thunderbolt / USB-C Port (Downstream)"
    }
    public var roleSummary: String {
        let pwr = portRole == 1 ? "Source (DFP)" : "Sink (UFP)"
        let data = dataRole == 1 ? "DFP" : "UFP"
        return "\(pwr) • Data \(data)"
    }
    public var orientationLabel: String { plugOrientation == 0 ? "Normal (CC1)" : "Flipped (CC2)" }

    enum CodingKeys: String, CodingKey {
        case route, addr, pid, reg75, valid
        case chipFw = "chip_fw"
        case plugPresent = "plug_present"
        case connState = "conn_state"
        case plugOrientation = "plug_orientation"
        case portRole = "port_role"
        case dataRole = "data_role"
        case vbusStatus = "vbus_status"
        case powerStatus = "power_status"
        case dpConfigured = "dp_configured"
        case dpHpdHigh = "dp_hpd_high"
        case dpRawHex = "dp_raw_hex"
        case dockMaxWatts = "dock_max_watts"
        case activePdo = "active_pdo"
        case pdos
    }
}

public struct DaemonEvent: Codable, Equatable, Identifiable, Sendable {
    public let ts: Double
    public let kind: String
    public let detail: String
    public let heldMs: Int

    public var id: String { "\(ts)-\(kind)-\(detail)" }
    public var date: Date { Date(timeIntervalSince1970: ts) }

    enum CodingKeys: String, CodingKey {
        case ts, kind, detail
        case heldMs = "held_ms"
    }

    public init(ts: Double, kind: String, detail: String, heldMs: Int) {
        self.ts = ts
        self.kind = kind
        self.detail = detail
        self.heldMs = heldMs
    }
}

public struct DaemonSnapshot: Codable, Equatable, Sendable {
    public let type: String
    public let ts: Double
    public let pid: Int
    public let uptimeS: Int
    public let dockConnected: Bool
    public let buttonPressed: Bool
    public let testMode: Bool
    public let caffeineActive: Bool
    public let displaysAwake: Bool
    public let configEnabled: Bool
    public let ports: [PDPortTelemetry]
    public let recentEvents: [DaemonEvent]

    enum CodingKeys: String, CodingKey {
        case type, ts, pid
        case uptimeS = "uptime_s"
        case dockConnected = "dock_connected"
        case buttonPressed = "button_pressed"
        case testMode = "test_mode"
        case caffeineActive = "caffeine_active"
        case displaysAwake = "displays_awake"
        case configEnabled = "config_enabled"
        case ports
        case recentEvents = "recent_events"
    }
}

// MARK: - Host Power, Thunderbolt, USB, Display, Audio, Ethernet Models

public struct PowerSample: Identifiable, Equatable, Sendable {
    public let id = UUID()
    public let timestamp: Date
    public let systemPowerWatts: Double
    public let batteryWatts: Double
    public let voltageV: Double

    public init(timestamp: Date, systemPowerWatts: Double, batteryWatts: Double, voltageV: Double) {
        self.timestamp = timestamp
        self.systemPowerWatts = systemPowerWatts
        self.batteryWatts = batteryWatts
        self.voltageV = voltageV
    }
}

public struct HostPowerTelemetry: Equatable, Sendable {
    public let externalConnected: Bool
    public let isCharging: Bool
    public let batteryPercent: Int
    public let adapterWatts: Int
    public let adapterVoltageV: Double
    public let adapterCurrentA: Double
    public let liveVoltageV: Double
    public let liveCurrentA: Double
    public let liveSystemPowerW: Double
    public let liveBatteryPowerW: Double
    public let liveMacSystemLoadW: Double
    public let macDownstreamOutW: Double
    public let isRealTimeSMC: Bool
    public let offeredPDOs: [(voltageV: Double, currentA: Double)]

    public static func == (lhs: HostPowerTelemetry, rhs: HostPowerTelemetry) -> Bool {
        lhs.externalConnected == rhs.externalConnected &&
        lhs.isCharging == rhs.isCharging &&
        lhs.batteryPercent == rhs.batteryPercent &&
        lhs.adapterWatts == rhs.adapterWatts &&
        lhs.liveSystemPowerW == rhs.liveSystemPowerW &&
        lhs.liveVoltageV == rhs.liveVoltageV &&
        lhs.liveCurrentA == rhs.liveCurrentA &&
        lhs.macDownstreamOutW == rhs.macDownstreamOutW
    }

    public init(
        externalConnected: Bool = false,
        isCharging: Bool = false,
        batteryPercent: Int = 0,
        adapterWatts: Int = 0,
        adapterVoltageV: Double = 0,
        adapterCurrentA: Double = 0,
        liveVoltageV: Double = 0,
        liveCurrentA: Double = 0,
        liveSystemPowerW: Double = 0,
        liveBatteryPowerW: Double = 0,
        liveMacSystemLoadW: Double = 0,
        macDownstreamOutW: Double = 0,
        isRealTimeSMC: Bool = false,
        offeredPDOs: [(voltageV: Double, currentA: Double)] = []
    ) {
        self.externalConnected = externalConnected
        self.isCharging = isCharging
        self.batteryPercent = batteryPercent
        self.adapterWatts = adapterWatts
        self.adapterVoltageV = adapterVoltageV
        self.adapterCurrentA = adapterCurrentA
        self.liveVoltageV = liveVoltageV
        self.liveCurrentA = liveCurrentA
        self.liveSystemPowerW = liveSystemPowerW
        self.liveBatteryPowerW = liveBatteryPowerW
        self.liveMacSystemLoadW = liveMacSystemLoadW
        self.macDownstreamOutW = macDownstreamOutW
        self.isRealTimeSMC = isRealTimeSMC
        self.offeredPDOs = offeredPDOs
    }
}

public struct ThunderboltLinkInfo: Equatable, Sendable {
    public let connected: Bool
    public let deviceName: String
    public let vendorName: String
    public let uid: String
    public let mode: String
    public let upstreamSpeed: String
    public let nvmFirmwareVersion: String
    public let linkControllerVersion: String
    public let receptaclePort: String
    public let downstreamConnected: Bool
    public let downstreamSpeed: String

    public init(
        connected: Bool = false,
        deviceName: String = "WD19TB Thunderbolt Dock",
        vendorName: String = "Dell",
        uid: String = "",
        mode: String = "Thunderbolt 3",
        upstreamSpeed: String = "",
        nvmFirmwareVersion: String = "",
        linkControllerVersion: String = "",
        receptaclePort: String = "",
        downstreamConnected: Bool = false,
        downstreamSpeed: String = ""
    ) {
        self.connected = connected
        self.deviceName = deviceName
        self.vendorName = vendorName
        self.uid = uid
        self.mode = mode
        self.upstreamSpeed = upstreamSpeed
        self.nvmFirmwareVersion = nvmFirmwareVersion
        self.linkControllerVersion = linkControllerVersion
        self.receptaclePort = receptaclePort
        self.downstreamConnected = downstreamConnected
        self.downstreamSpeed = downstreamSpeed
    }
}

public struct USBDeviceNode: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let vendorID: UInt16
    public let productID: UInt16
    public let locationID: UInt32
    public let speedLabel: String
    public let isHub: Bool
    public let allocatedMilliamps: Int
    public let children: [USBDeviceNode]

    public var allocatedWatts: Double { Double(allocatedMilliamps) * 5.0 / 1000.0 }
    public var vidPidHex: String { String(format: "%04x:%04x", vendorID, productID) }

    public init(id: String, name: String, vendorID: UInt16, productID: UInt16, locationID: UInt32, speedLabel: String, isHub: Bool, allocatedMilliamps: Int, children: [USBDeviceNode]) {
        self.id = id
        self.name = name
        self.vendorID = vendorID
        self.productID = productID
        self.locationID = locationID
        self.speedLabel = speedLabel
        self.isHub = isHub
        self.allocatedMilliamps = allocatedMilliamps
        self.children = children
    }
}

public struct DockVolumeInfo: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let bsdName: String
    public let mountPath: String

    public init(id: String, name: String, bsdName: String, mountPath: String) {
        self.id = id
        self.name = name
        self.bsdName = bsdName
        self.mountPath = mountPath
    }
}

public enum MonitorInputSource: UInt16, CaseIterable, Identifiable, Sendable {
    case displayPort1 = 0x0F
    case displayPort2 = 0x10
    case hdmi1 = 0x11
    case hdmi2 = 0x12
    case usbC = 0x1B

    public var id: UInt16 { rawValue }
    public var label: String {
        switch self {
        case .displayPort1: return "DisplayPort 1"
        case .displayPort2: return "DisplayPort 2"
        case .hdmi1: return "HDMI 1"
        case .hdmi2: return "HDMI 2"
        case .usbC: return "USB-C"
        }
    }
}

public struct ExternalDisplayInfo: Identifiable, Equatable, Sendable {
    public let id: UInt32
    public let name: String
    public let width: Int
    public let height: Int
    public let refreshRateHz: Double
    public let isBuiltIn: Bool
    public let isAsleep: Bool
    public let ddcAvailable: Bool
    public let ddcResponsive: Bool
    public var brightness: Int
    public var maxBrightness: Int
    public var contrast: Int
    public var maxContrast: Int
    public var inputSource: UInt16
    public let avServiceLocation: String

    public var resolutionLabel: String {
        if refreshRateHz > 1 {
            return "\(width) × \(height) @ \(Int(refreshRateHz.rounded())) Hz"
        }
        return "\(width) × \(height)"
    }

    public init(
        id: UInt32,
        name: String,
        width: Int,
        height: Int,
        refreshRateHz: Double,
        isBuiltIn: Bool,
        isAsleep: Bool,
        ddcAvailable: Bool,
        ddcResponsive: Bool,
        brightness: Int = 50,
        maxBrightness: Int = 100,
        contrast: Int = 50,
        maxContrast: Int = 100,
        inputSource: UInt16 = 0,
        avServiceLocation: String = ""
    ) {
        self.id = id
        self.name = name
        self.width = width
        self.height = height
        self.refreshRateHz = refreshRateHz
        self.isBuiltIn = isBuiltIn
        self.isAsleep = isAsleep
        self.ddcAvailable = ddcAvailable
        self.ddcResponsive = ddcResponsive
        self.brightness = brightness
        self.maxBrightness = maxBrightness
        self.contrast = contrast
        self.maxContrast = maxContrast
        self.inputSource = inputSource
        self.avServiceLocation = avServiceLocation
    }
}

public struct AudioDeviceInfo: Identifiable, Equatable, Sendable {
    public let id: UInt32
    public let uid: String
    public let name: String
    public let transportLabel: String
    public let hasOutput: Bool
    public let hasInput: Bool
    public let isDefaultOutput: Bool
    public let isDefaultInput: Bool
    public let isDockRelated: Bool
    public let sampleRateHz: Double
    public var volume: Float
    public var isMuted: Bool

    public init(
        id: UInt32,
        uid: String,
        name: String,
        transportLabel: String,
        hasOutput: Bool,
        hasInput: Bool,
        isDefaultOutput: Bool,
        isDefaultInput: Bool,
        isDockRelated: Bool,
        sampleRateHz: Double,
        volume: Float,
        isMuted: Bool
    ) {
        self.id = id
        self.uid = uid
        self.name = name
        self.transportLabel = transportLabel
        self.hasOutput = hasOutput
        self.hasInput = hasInput
        self.isDefaultOutput = isDefaultOutput
        self.isDefaultInput = isDefaultInput
        self.isDockRelated = isDockRelated
        self.sampleRateHz = sampleRateHz
        self.volume = volume
        self.isMuted = isMuted
    }
}

public struct EthernetInterfaceInfo: Identifiable, Equatable, Sendable {
    public let id: String
    public let bsdName: String
    public let friendlyName: String
    public let hardwarePortName: String
    public let macAddress: String
    public let isDockBuiltIn: Bool
    public let linkActive: Bool
    public let speedMbps: Int
    public let mediaDescription: String
    public let ipv4: String
    public let ipv6: String
    public let rxBytesPerSec: Double
    public let txBytesPerSec: Double
    public let totalRxBytes: UInt64
    public let totalTxBytes: UInt64

    public init(
        id: String,
        bsdName: String,
        friendlyName: String,
        hardwarePortName: String,
        macAddress: String,
        isDockBuiltIn: Bool,
        linkActive: Bool,
        speedMbps: Int,
        mediaDescription: String,
        ipv4: String,
        ipv6: String,
        rxBytesPerSec: Double,
        txBytesPerSec: Double,
        totalRxBytes: UInt64,
        totalTxBytes: UInt64
    ) {
        self.id = id
        self.bsdName = bsdName
        self.friendlyName = friendlyName
        self.hardwarePortName = hardwarePortName
        self.macAddress = macAddress
        self.isDockBuiltIn = isDockBuiltIn
        self.linkActive = linkActive
        self.speedMbps = speedMbps
        self.mediaDescription = mediaDescription
        self.ipv4 = ipv4
        self.ipv6 = ipv6
        self.rxBytesPerSec = rxBytesPerSec
        self.txBytesPerSec = txBytesPerSec
        self.totalRxBytes = totalRxBytes
        self.totalTxBytes = totalTxBytes
    }
}

public struct LVFSCheckResult: Equatable, Sendable {
    public let checkedAt: Date
    public let latestVersion: String
    public let summary: String
    public let releaseURL: String
    public let errorMessage: String?

    public init(checkedAt: Date, latestVersion: String, summary: String, releaseURL: String, errorMessage: String? = nil) {
        self.checkedAt = checkedAt
        self.latestVersion = latestVersion
        self.summary = summary
        self.releaseURL = releaseURL
        self.errorMessage = errorMessage
    }
}
