import CDDCBridge
import Foundation
import IOKit

/// Read-only host telemetry: AppleSmartBattery PD power draw, Thunderbolt 3 link info,
/// and live USB topology rooted at the dock's Thunderbolt XHCI controller (`AppleUSBXHCITR`).
public final class HostTelemetryService: Sendable {
    public init() {}

    // MARK: - Host Power Delivery & Battery Telemetry (IOKit AppleSmartBattery)

    public func readPowerTelemetry() -> HostPowerTelemetry {
        let svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard svc != IO_OBJECT_NULL else { return HostPowerTelemetry() }
        defer { IOObjectRelease(svc) }

        var propsRef: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(svc, &propsRef, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let dict = propsRef?.takeRetainedValue() as? [String: Any] else {
            return HostPowerTelemetry()
        }

        let extConn = (dict["ExternalConnected"] as? Bool) ?? false
        let isCharging = (dict["IsCharging"] as? Bool) ?? false
        let cap = (dict["CurrentCapacity"] as? Int) ?? 0

        var adapterWatts = 0
        var adapterVoltV = 0.0
        var adapterCurrA = 0.0
        var offered: [(Double, Double)] = []
        if let ad = dict["AdapterDetails"] as? [String: Any] {
            adapterWatts = (ad["Watts"] as? Int) ?? 0
            adapterVoltV = Double((ad["AdapterVoltage"] as? Int) ?? 0) / 1000.0
            adapterCurrA = Double((ad["Current"] as? Int) ?? 0) / 1000.0
            if let menu = ad["UsbHvcMenu"] as? [[String: Any]] {
                for item in menu {
                    let mv = Double((item["MaxVoltage"] as? Int) ?? 0) / 1000.0
                    let ma = Double((item["MaxCurrent"] as? Int) ?? 0) / 1000.0
                    if mv > 0 { offered.append((mv, ma)) }
                }
            }
        }

        var liveVoltV = adapterVoltV
        var liveCurrA = 0.0
        var liveSysW = 0.0
        var liveBattW = 0.0
        var liveMacLoadW = 0.0
        var macDownstreamOutW = 0.0
        var isRealTimeSMC = false

        if let pt = dict["PowerTelemetryData"] as? [String: Any] {
            if let v = pt["SystemVoltageIn"] as? Int, v > 0 {
                liveVoltV = Double(v) / 1000.0
            }
            if let c = pt["SystemCurrentIn"] as? Int {
                liveCurrA = Double(c) / 1000.0
            }
            if let p = pt["SystemPowerIn"] as? Int {
                liveSysW = Double(p) / 1000.0
            }
            if let bp = pt["BatteryPower"] as? Int64 {
                liveBattW = Double(bp) / 1000.0
            } else if let bpu = pt["BatteryPower"] as? UInt64 {
                liveBattW = Double(Int64(bitPattern: bpu)) / 1000.0
            }
        }

        if let outPorts = dict["PowerOutDetails"] as? [[String: Any]] {
            var totalMw = 0.0
            for p in outPorts {
                if let w = p["Watts"] as? Int, w > 0 { totalMw += Double(w) }
                if let vc = p["VConnPower"] as? Int, vc > 0 { totalMw += Double(vc) }
            }
            macDownstreamOutW = totalMw / 1000.0
        }

        // Prefer sub-second real-time AppleSMC sensors (PDTR / VD0R / ID0R / PSTR / PPBR)
        var smc = WDSMCPowerInfo()
        if wd_smc_read_power(&smc), smc.valid {
            isRealTimeSMC = true
            if smc.dc_in_watts >= 0 { liveSysW = smc.dc_in_watts }
            if smc.dc_in_volts > 0.5 { liveVoltV = smc.dc_in_volts }
            if smc.dc_in_amps >= 0 { liveCurrA = smc.dc_in_amps }
            if smc.system_watts >= 0 { liveMacLoadW = smc.system_watts }
            liveBattW = smc.battery_watts
        }

        return HostPowerTelemetry(
            externalConnected: extConn,
            isCharging: isCharging,
            batteryPercent: cap,
            adapterWatts: adapterWatts,
            adapterVoltageV: adapterVoltV,
            adapterCurrentA: adapterCurrA,
            liveVoltageV: liveVoltV,
            liveCurrentA: liveCurrA,
            liveSystemPowerW: liveSysW,
            liveBatteryPowerW: liveBattW,
            liveMacSystemLoadW: liveMacLoadW,
            macDownstreamOutW: macDownstreamOutW,
            isRealTimeSMC: isRealTimeSMC,
            offeredPDOs: offered
        )
    }

    // MARK: - Thunderbolt 3 Link Topology (`system_profiler SPThunderboltDataType -json`)

    public func readThunderboltInfo() -> ThunderboltLinkInfo {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/sbin/system_profiler")
        proc.arguments = ["SPThunderboltDataType", "-json"]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
        } catch {
            return ThunderboltLinkInfo()
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()

        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let buses = root["SPThunderboltDataType"] as? [[String: Any]] else {
            return ThunderboltLinkInfo()
        }

        for bus in buses {
            let busReceptacle = ((bus["receptacle_1_tag"] as? [String: Any])?["receptacle_id_key"] as? String) ?? ""
            guard let items = bus["_items"] as? [[String: Any]] else { continue }
            for dev in items {
                let name = (dev["device_name_key"] as? String) ?? (dev["_name"] as? String) ?? ""
                let vid = (dev["vendor_id_key"] as? String) ?? ""
                let did = (dev["device_id_key"] as? String) ?? ""
                if name.localizedCaseInsensitiveContains("WD19") ||
                   did.localizedCaseInsensitiveContains("B070") ||
                   vid.localizedCaseInsensitiveContains("00D4") {
                    let uid = (dev["switch_uid_key"] as? String) ?? ""
                    let mode = (dev["mode_key"] as? String) ?? "Thunderbolt 3"
                    let fw = (dev["switch_version_key"] as? String) ?? ""
                    let r1 = dev["receptacle_1_tag"] as? [String: Any]
                    let r2 = dev["receptacle_2_tag"] as? [String: Any]
                    let upSpeed = (r1?["current_speed_key"] as? String) ?? "40 Gb/s"
                    let lcFw = (r1?["lc_version_key"] as? String) ?? (r2?["lc_version_key"] as? String) ?? ""
                    let downStatus = (r2?["receptacle_status_key"] as? String) ?? ""
                    let downConnected = downStatus.localizedCaseInsensitiveContains("connected") && !downStatus.localizedCaseInsensitiveContains("No device")
                    let downSpeed = (r2?["current_speed_key"] as? String) ?? "Up to 40 Gb/s"

                    return ThunderboltLinkInfo(
                        connected: true,
                        deviceName: name.isEmpty ? "WD19TB Thunderbolt Dock" : name,
                        vendorName: (dev["vendor_name_key"] as? String) ?? "Dell",
                        uid: uid,
                        mode: mode,
                        upstreamSpeed: upSpeed,
                        nvmFirmwareVersion: fw,
                        linkControllerVersion: lcFw,
                        receptaclePort: busReceptacle.isEmpty ? "Thunderbolt Port" : "Port \(busReceptacle)",
                        downstreamConnected: downConnected,
                        downstreamSpeed: downSpeed
                    )
                }
            }
        }
        return ThunderboltLinkInfo()
    }

    // MARK: - USB Port Tree under Dock Thunderbolt XHCI (`AppleUSBXHCITR`)

    public func readDockUSBTree() -> [USBDeviceNode] {
        var iter: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("AppleUSBXHCITR"), &iter) == KERN_SUCCESS else {
            return []
        }
        defer { IOObjectRelease(iter) }

        var roots: [USBDeviceNode] = []
        while true {
            let xhci = IOIteratorNext(iter)
            if xhci == IO_OBJECT_NULL { break }
            defer { IOObjectRelease(xhci) }

            let children = collectUSBChildren(of: xhci)
            if !children.isEmpty {
                roots.append(contentsOf: children)
            }
        }
        return roots.sorted { $0.locationID < $1.locationID }
    }

    private func collectUSBChildren(of entry: io_registry_entry_t) -> [USBDeviceNode] {
        var childIter: io_iterator_t = 0
        guard IORegistryEntryGetChildIterator(entry, "IOUSB", &childIter) == KERN_SUCCESS else {
            return []
        }
        defer { IOObjectRelease(childIter) }

        var nodes: [USBDeviceNode] = []
        while true {
            let child = IOIteratorNext(childIter)
            if child == IO_OBJECT_NULL { break }
            defer { IOObjectRelease(child) }

            var propsRef: Unmanaged<CFMutableDictionary>?
            guard IORegistryEntryCreateCFProperties(child, &propsRef, kCFAllocatorDefault, 0) == KERN_SUCCESS,
                  let dict = propsRef?.takeRetainedValue() as? [String: Any] else {
                continue
            }

            let vid = UInt16(truncatingIfNeeded: (dict["idVendor"] as? NSNumber)?.uint64Value ?? 0)
            let pid = UInt16(truncatingIfNeeded: (dict["idProduct"] as? NSNumber)?.uint64Value ?? 0)
            let loc = UInt32(truncatingIfNeeded: (dict["locationID"] as? NSNumber)?.uint64Value ?? 0)
            guard vid != 0 || pid != 0 else { continue }

            var nameBuf = [CChar](repeating: 0, count: 128)
            _ = IORegistryEntryGetName(child, &nameBuf)
            let rawName = String(decoding: nameBuf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            let prodName = (dict["USB Product Name"] as? String)
                ?? (dict["kUSBProductString"] as? String)
                ?? rawName

            let devClass = (dict["bDeviceClass"] as? Int) ?? 0
            let isHub = devClass == 9
            let linkSpeed = (dict["UsbLinkSpeed"] as? Int64) ?? 0
            let speedCode = (dict["USBSpeed"] as? Int) ?? (dict["Device Speed"] as? Int) ?? -1
            let speedLabel: String = {
                if linkSpeed >= 10_000_000_000 { return "10 Gb/s (USB 3.1 Gen2)" }
                if linkSpeed >= 5_000_000_000 { return "5 Gb/s (USB 3.0)" }
                if linkSpeed >= 480_000_000 { return "480 Mb/s (USB 2.0)" }
                if linkSpeed >= 12_000_000 { return "12 Mb/s (USB 1.1)" }
                if linkSpeed > 0 { return "1.5 Mb/s" }
                switch speedCode {
                case 5: return "10 Gb/s"
                case 4: return "5 Gb/s"
                case 3: return "480 Mb/s"
                case 1, 2: return "12 Mb/s"
                default: return "USB"
                }
            }()

            let allocatedMa = (dict["UsbPowerSinkAllocation"] as? Int)
                ?? (dict["kUSBCurrentAllocation"] as? Int)
                ?? (dict["PortCurrentAllocation"] as? Int)
                ?? (dict["Bus Power Available"] as? Int)
                ?? 0

            let subNodes = collectUSBChildren(of: child)
            nodes.append(USBDeviceNode(
                id: String(format: "%08x-%04x-%04x", loc, vid, pid),
                name: prodName,
                vendorID: vid,
                productID: pid,
                locationID: loc,
                speedLabel: speedLabel,
                isHub: isHub,
                allocatedMilliamps: allocatedMa,
                children: subNodes.sorted { $0.locationID < $1.locationID }
            ))
        }
        return nodes
    }
}
