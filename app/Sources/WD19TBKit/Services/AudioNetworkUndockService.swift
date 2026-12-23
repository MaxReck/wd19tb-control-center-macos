import CDDCBridge
import CoreAudio
import DiskArbitration
import Foundation
import IOKit
import IOKit.storage

/// Manages CoreAudio routing, dock Ethernet inspection & Wi-Fi toggle, and DiskArbitration Safe Undock.
public final class AudioNetworkUndockService: @unchecked Sendable {
    private var lastEthSample: [String: (rx: UInt64, tx: UInt64, time: Date)] = [:]
    private let ethLock = NSLock()

    public init() {}

    // MARK: - CoreAudio Devices & Routing

    public func listAudioDevices() -> [AudioDeviceInfo] {
        var propSize: UInt32 = 0
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &propSize) == noErr,
              propSize > 0 else {
            return []
        }

        let count = Int(propSize) / MemoryLayout<AudioDeviceID>.size
        var ids = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &propSize, &ids) == noErr else {
            return []
        }

        let defOut = defaultAudioDeviceID(isInput: false)
        let defIn = defaultAudioDeviceID(isInput: true)

        var devices: [AudioDeviceInfo] = []
        for dev in ids {
            let name = audioStringProp(dev, selector: kAudioDevicePropertyDeviceNameCFString) ?? "Audio Device"
            let uid = audioStringProp(dev, selector: kAudioDevicePropertyDeviceUID) ?? "\(dev)"
            let outCh = channelCount(dev, scope: kAudioDevicePropertyScopeOutput)
            let inCh = channelCount(dev, scope: kAudioDevicePropertyScopeInput)
            guard outCh > 0 || inCh > 0 else { continue }

            let transport = transportType(dev)
            let sr = sampleRate(dev)
            let scope: AudioObjectPropertyScope = outCh > 0 ? kAudioDevicePropertyScopeOutput : kAudioDevicePropertyScopeInput
            let vol = deviceVolume(dev, scope: scope)
            let muted = deviceMuted(dev, scope: scope)

            let isDock = transport == "DisplayPort"
                || name.localizedCaseInsensitiveContains("Realtek USB")
                || name.localizedCaseInsensitiveContains("DELL")
                || name.localizedCaseInsensitiveContains("MSI")
                || transport == "USB"

            devices.append(AudioDeviceInfo(
                id: dev,
                uid: uid,
                name: name,
                transportLabel: transport,
                hasOutput: outCh > 0,
                hasInput: inCh > 0,
                isDefaultOutput: dev == defOut,
                isDefaultInput: dev == defIn,
                isDockRelated: isDock,
                sampleRateHz: sr,
                volume: vol,
                isMuted: muted
            ))
        }
        return devices.sorted {
            if $0.isDockRelated != $1.isDockRelated { return $0.isDockRelated }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    @discardableResult
    public func setDefaultAudioDevice(id: AudioDeviceID, isInput: Bool) -> Bool {
        var dev = id
        var addr = AudioObjectPropertyAddress(
            mSelector: isInput ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let st = AudioObjectSetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &addr,
            0,
            nil,
            UInt32(MemoryLayout<AudioDeviceID>.size),
            &dev
        )
        return st == noErr
    }

    @discardableResult
    public func setDefaultAudioDevice(uid: String, isInput: Bool) -> Bool {
        guard !uid.isEmpty,
              let dev = listAudioDevices().first(where: { $0.uid == uid && (isInput ? $0.hasInput : $0.hasOutput) }) else {
            return false
        }
        return setDefaultAudioDevice(id: dev.id, isInput: isInput)
    }

    public func setVolume(deviceID: AudioDeviceID, isInput: Bool, volume: Float) {
        let scope = isInput ? kAudioDevicePropertyScopeInput : kAudioDevicePropertyScopeOutput
        var v = max(0.0, min(1.0, volume))
        for elem: UInt32 in [kAudioObjectPropertyElementMain, 1, 2] {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyVolumeScalar,
                mScope: scope,
                mElement: elem
            )
            if AudioObjectHasProperty(deviceID, &addr) {
                var settable: DarwinBoolean = false
                if AudioObjectIsPropertySettable(deviceID, &addr, &settable) == noErr, settable.boolValue {
                    _ = AudioObjectSetPropertyData(deviceID, &addr, 0, nil, UInt32(MemoryLayout<Float32>.size), &v)
                }
            }
        }
    }

    public func setMuted(deviceID: AudioDeviceID, isInput: Bool, muted: Bool) {
        let scope = isInput ? kAudioDevicePropertyScopeInput : kAudioDevicePropertyScopeOutput
        var m: UInt32 = muted ? 1 : 0
        for elem: UInt32 in [kAudioObjectPropertyElementMain, 1] {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyMute,
                mScope: scope,
                mElement: elem
            )
            if AudioObjectHasProperty(deviceID, &addr) {
                _ = AudioObjectSetPropertyData(deviceID, &addr, 0, nil, UInt32(MemoryLayout<UInt32>.size), &m)
                break
            }
        }
    }

    private func defaultAudioDeviceID(isInput: Bool) -> AudioDeviceID {
        var dev: AudioDeviceID = kAudioObjectUnknown
        var sz = UInt32(MemoryLayout<AudioDeviceID>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: isInput ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        _ = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &sz, &dev)
        return dev
    }

    private func audioStringProp(_ dev: AudioDeviceID, selector: AudioObjectPropertySelector) -> String? {
        var addr = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var cfStr: Unmanaged<CFString>?
        var sz = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let st = AudioObjectGetPropertyData(dev, &addr, 0, nil, &sz, &cfStr)
        guard st == noErr, let str = cfStr?.takeRetainedValue() else { return nil }
        return str as String
    }

    private func channelCount(_ dev: AudioDeviceID, scope: AudioObjectPropertyScope) -> Int {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        var sz: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(dev, &addr, 0, nil, &sz) == noErr, sz > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(sz), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(dev, &addr, 0, nil, &sz, raw) == noErr else { return 0 }
        let abl = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return abl.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    private func transportType(_ dev: AudioDeviceID) -> String {
        var val: UInt32 = 0
        var sz = UInt32(MemoryLayout<UInt32>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyData(dev, &addr, 0, nil, &sz, &val) == noErr else { return "Other" }
        switch val {
        case kAudioDeviceTransportTypeBuiltIn: return "Built-in"
        case kAudioDeviceTransportTypeUSB: return "USB"
        case kAudioDeviceTransportTypeDisplayPort: return "DisplayPort"
        case kAudioDeviceTransportTypeHDMI: return "HDMI"
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: return "Bluetooth"
        case kAudioDeviceTransportTypeVirtual: return "Virtual"
        case kAudioDeviceTransportTypeThunderbolt: return "Thunderbolt"
        default: return "Other"
        }
    }

    private func sampleRate(_ dev: AudioDeviceID) -> Double {
        var sr: Float64 = 0
        var sz = UInt32(MemoryLayout<Float64>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        _ = AudioObjectGetPropertyData(dev, &addr, 0, nil, &sz, &sr)
        return sr
    }

    private func deviceVolume(_ dev: AudioDeviceID, scope: AudioObjectPropertyScope) -> Float {
        var vol: Float32 = 0
        var sz = UInt32(MemoryLayout<Float32>.size)
        for elem: UInt32 in [kAudioObjectPropertyElementMain, 1] {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyVolumeScalar,
                mScope: scope,
                mElement: elem
            )
            if AudioObjectHasProperty(dev, &addr),
               AudioObjectGetPropertyData(dev, &addr, 0, nil, &sz, &vol) == noErr {
                return vol
            }
        }
        return 0.5
    }

    private func deviceMuted(_ dev: AudioDeviceID, scope: AudioObjectPropertyScope) -> Bool {
        var muted: UInt32 = 0
        var sz = UInt32(MemoryLayout<UInt32>.size)
        for elem: UInt32 in [kAudioObjectPropertyElementMain, 1] {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyMute,
                mScope: scope,
                mElement: elem
            )
            if AudioObjectHasProperty(dev, &addr),
               AudioObjectGetPropertyData(dev, &addr, 0, nil, &sz, &muted) == noErr {
                return muted != 0
            }
        }
        return false
    }

    // MARK: - Dock Ethernet Interfaces & Wi-Fi Control

    public func readDockEthernetInterfaces() -> [EthernetInterfaceInfo] {
        var iter: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOEthernetInterface"), &iter) == KERN_SUCCESS else {
            return []
        }
        defer { IOObjectRelease(iter) }

        let now = Date()
        var results: [EthernetInterfaceInfo] = []

        while true {
            let iface = IOIteratorNext(iter)
            if iface == IO_OBJECT_NULL { break }
            defer { IOObjectRelease(iface) }

            guard let bsdName = IORegistryEntryCreateCFProperty(iface, "BSD Name" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String else {
                continue
            }

            let ancestorInfo = inspectDockAncestor(of: iface)
            guard ancestorInfo.isOnDockXHCI else { continue }

            var media = WDEthernetMediaInfo()
            _ = wd_eth_get_media(bsdName, &media)
            var stats = WDEthernetStats()
            guard wd_eth_get_stats(bsdName, &stats) else { continue }

            var rxRate = 0.0
            var txRate = 0.0
            ethLock.lock()
            if let prev = lastEthSample[bsdName] {
                let dt = now.timeIntervalSince(prev.time)
                if dt > 0.2 {
                    if stats.rx_bytes >= prev.rx { rxRate = Double(stats.rx_bytes - prev.rx) / dt }
                    if stats.tx_bytes >= prev.tx { txRate = Double(stats.tx_bytes - prev.tx) / dt }
                }
            }
            lastEthSample[bsdName] = (stats.rx_bytes, stats.tx_bytes, now)
            ethLock.unlock()

            let mediaDesc = withUnsafePointer(to: &media.media_description) { ptr in
                ptr.withMemoryRebound(to: CChar.self, capacity: 64) { String(cString: $0) }
            }
            let statsMac = withUnsafePointer(to: &stats.mac) { ptr in
                ptr.withMemoryRebound(to: CChar.self, capacity: 32) { String(cString: $0) }
            }
            let mac = readIORegistryMAC(for: iface) ?? statsMac
            let ipv4 = withUnsafePointer(to: &stats.ipv4) { ptr in
                ptr.withMemoryRebound(to: CChar.self, capacity: 64) { String(cString: $0) }
            }
            let ipv6 = withUnsafePointer(to: &stats.ipv6) { ptr in
                ptr.withMemoryRebound(to: CChar.self, capacity: 128) { String(cString: $0) }
            }

            let friendly = ancestorInfo.isDellDockDirect
                ? "WD19TB Built-In Gigabit LAN"
                : "Downstream Dock / Monitor LAN"

            results.append(EthernetInterfaceInfo(
                id: bsdName,
                bsdName: bsdName,
                friendlyName: friendly,
                hardwarePortName: "USB 10/100/1000 LAN",
                macAddress: mac,
                isDockBuiltIn: ancestorInfo.isDellDockDirect,
                linkActive: media.link_active,
                speedMbps: Int(media.speed_mbps),
                mediaDescription: mediaDesc,
                ipv4: ipv4,
                ipv6: ipv6,
                rxBytesPerSec: rxRate,
                txBytesPerSec: txRate,
                totalRxBytes: stats.rx_bytes,
                totalTxBytes: stats.tx_bytes
            ))
        }
        return results.sorted {
            if $0.isDockBuiltIn != $1.isDockBuiltIn { return $0.isDockBuiltIn }
            return $0.bsdName < $1.bsdName
        }
    }

    public func renewDHCP(bsdName: String) -> (ok: Bool, message: String) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/sbin/ipconfig")
        proc.arguments = ["set", bsdName, "DHCP"]
        let errPipe = Pipe()
        proc.standardError = errPipe
        proc.standardOutput = FileHandle.nullDevice
        do {
            try proc.run()
            proc.waitUntilExit()
            if proc.terminationStatus == 0 {
                return (true, "DHCP lease renewed on \(bsdName)")
            }
            let errText = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            return (false, errText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Renew DHCP requires admin privileges" : errText.trimmingCharacters(in: .whitespacesAndNewlines))
        } catch {
            return (false, error.localizedDescription)
        }
    }

    public func setWiFiPower(enabled: Bool) -> (ok: Bool, message: String) {
        guard let wifiDev = findWiFiDeviceName() else {
            return (false, "Wi-Fi interface not found")
        }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/sbin/networksetup")
        proc.arguments = ["-setairportpower", wifiDev, enabled ? "on" : "off"]
        let errPipe = Pipe()
        proc.standardError = errPipe
        proc.standardOutput = FileHandle.nullDevice
        do {
            try proc.run()
            proc.waitUntilExit()
            if proc.terminationStatus == 0 {
                return (true, "Wi-Fi (\(wifiDev)) turned \(enabled ? "on" : "off")")
            }
            let errText = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            return (false, errText.trimmingCharacters(in: .whitespacesAndNewlines))
        } catch {
            return (false, error.localizedDescription)
        }
    }

    private func findWiFiDeviceName() -> String? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/sbin/networksetup")
        proc.arguments = ["-listallhardwareports"]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        guard (try? proc.run()) != nil else { return nil }
        let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        proc.waitUntilExit()
        let lines = out.components(separatedBy: .newlines)
        for i in 0..<lines.count {
            if lines[i].contains("Hardware Port: Wi-Fi") || lines[i].contains("Hardware Port: AirPort") {
                if i + 1 < lines.count, lines[i + 1].hasPrefix("Device: ") {
                    return lines[i + 1].replacingOccurrences(of: "Device: ", with: "").trimmingCharacters(in: .whitespaces)
                }
            }
        }
        return "en0"
    }

    // MARK: - Safe Undock (DiskArbitration)

    public func listDockMountedVolumes() -> [DockVolumeInfo] {
        guard let session = DASessionCreate(kCFAllocatorDefault) else { return [] }
        var iter: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(kIOMediaClass), &iter) == KERN_SUCCESS else {
            return []
        }
        defer { IOObjectRelease(iter) }

        var volumes: [DockVolumeInfo] = []
        var seenPaths = Set<String>()

        while true {
            let media = IOIteratorNext(iter)
            if media == IO_OBJECT_NULL { break }
            defer { IOObjectRelease(media) }

            guard inspectDockAncestor(of: media).isOnDockXHCI else { continue }
            guard let bsdName = IORegistryEntryCreateCFProperty(media, kIOBSDNameKey as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String else {
                continue
            }
            guard let disk = DADiskCreateFromBSDName(kCFAllocatorDefault, session, bsdName),
                  let desc = DADiskCopyDescription(disk) as? [String: Any],
                  let volURL = desc[kDADiskDescriptionVolumePathKey as String] as? URL else {
                continue
            }
            let mountPath = volURL.path
            guard !mountPath.isEmpty, mountPath != "/", !seenPaths.contains(mountPath) else { continue }
            seenPaths.insert(mountPath)

            let volName = (desc[kDADiskDescriptionVolumeNameKey as String] as? String) ?? volURL.lastPathComponent
            volumes.append(DockVolumeInfo(id: bsdName, name: volName, bsdName: bsdName, mountPath: mountPath))
        }
        return volumes
    }

    public func ejectAllDockVolumes() -> (ejectedCount: Int, errors: [String]) {
        let volumes = listDockMountedVolumes()
        if volumes.isEmpty {
            return (0, [])
        }
        var ejected = 0
        var errs: [String] = []
        for vol in volumes {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/sbin/diskutil")
            proc.arguments = ["eject", vol.bsdName]
            let errPipe = Pipe()
            proc.standardError = errPipe
            proc.standardOutput = FileHandle.nullDevice
            do {
                try proc.run()
                proc.waitUntilExit()
                if proc.terminationStatus == 0 {
                    ejected += 1
                } else {
                    let msg = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "Busy"
                    errs.append("\(vol.name): \(msg.trimmingCharacters(in: .whitespacesAndNewlines))")
                }
            } catch {
                errs.append("\(vol.name): \(error.localizedDescription)")
            }
        }
        return (ejected, errs)
    }

    private func readIORegistryMAC(for iface: io_registry_entry_t) -> String? {
        var parent: io_registry_entry_t = IO_OBJECT_NULL
        guard IORegistryEntryGetParentEntry(iface, kIOServicePlane, &parent) == KERN_SUCCESS,
              parent != IO_OBJECT_NULL else {
            return nil
        }
        defer { IOObjectRelease(parent) }
        guard let data = IORegistryEntryCreateCFProperty(parent, "IOMACAddress" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? Data,
              data.count == 6 else {
            return nil
        }
        return data.map { String(format: "%02x", $0) }.joined(separator: ":")
    }

    private func inspectDockAncestor(of entry: io_registry_entry_t) -> (isOnDockXHCI: Bool, isDellDockDirect: Bool) {
        var cur = entry
        IOObjectRetain(cur)
        defer { IOObjectRelease(cur) }

        var sawXHCI = false
        var sawDellDockHub = false

        for _ in 0..<14 {
            var nameBuf = [CChar](repeating: 0, count: 128)
            _ = IORegistryEntryGetName(cur, &nameBuf)
            let name = String(decoding: nameBuf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            if name.contains("AppleUSBXHCITR") {
                sawXHCI = true
                break
            }
            if name.localizedCaseInsensitiveContains("Dell dock") {
                sawDellDockHub = true
            }
            var parent: io_registry_entry_t = IO_OBJECT_NULL
            if IORegistryEntryGetParentEntry(cur, kIOServicePlane, &parent) != KERN_SUCCESS || parent == IO_OBJECT_NULL {
                break
            }
            IOObjectRelease(cur)
            cur = parent
        }
        return (sawXHCI, sawDellDockHub)
    }
}
