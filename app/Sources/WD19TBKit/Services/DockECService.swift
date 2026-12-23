import Foundation
import IOKit.hid

/// Strictly READ-ONLY Dell WD19TB Embedded Controller (EC) reader over USB HID-to-I2C (0x413c:0xb06e).
/// Never issues any EC write/reset/lock/flash command.
public final class DockECService: Sendable {
    private static let dellVID = 0x413C
    private static let wd19HubPID = 0xB06E

    private static let hubCmdReadData: UInt8 = 0xC0
    private static let hubCmdWriteData: UInt8 = 0x40
    private static let hubExtReadStatus: UInt8 = 0x09
    private static let hubExtI2CRead: UInt8 = 0xD6

    private static let i2cECAddress: UInt8 = 0xEC
    private static let ecCmdGetDockInfo: UInt32 = 0x02
    private static let ecCmdGetDockData: UInt32 = 0x03
    private static let ecCmdGetDockType: UInt32 = 0x05
    private static let ecCmdGetFwUpdateStatus: UInt32 = 0x0F

    public init() {}

    /// Performs a one-shot read-only poll of the connected WD19TB EC. Returns nil if no WD19TB dock is attached.
    public func readECInfo() -> DockECInfo? {
        let mgr = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        let match: [String: Any] = [
            kIOHIDVendorIDKey as String: Self.dellVID,
            kIOHIDProductIDKey as String: Self.wd19HubPID
        ]
        IOHIDManagerSetDeviceMatching(mgr, match as CFDictionary)
        guard IOHIDManagerOpen(mgr, IOOptionBits(kIOHIDOptionsTypeNone)) == kIOReturnSuccess else {
            return nil
        }
        defer { IOHIDManagerClose(mgr, IOOptionBits(kIOHIDOptionsTypeNone)) }

        guard let devSet = IOHIDManagerCopyDevices(mgr) as? Set<IOHIDDevice>,
              let dev = devSet.first else {
            return nil
        }

        guard IOHIDDeviceOpen(dev, IOOptionBits(kIOHIDOptionsTypeNone)) == kIOReturnSuccess else {
            return nil
        }
        defer { IOHIDDeviceClose(dev, IOOptionBits(kIOHIDOptionsTypeNone)) }

        // 1. Hub2 status / version
        var hubCmd = [UInt8](repeating: 0, count: 192)
        hubCmd[0] = Self.hubCmdReadData
        hubCmd[1] = Self.hubExtReadStatus
        hubCmd[6] = 12
        var hub2Ver = "unknown"
        if let resp = hidTransaction(dev: dev, outReport: hubCmd), resp.count >= 12 {
            hub2Ver = String(format: "%02x.%02x", resp[10], resp[11])
        }

        // 2. EC FW Update status (cmd 0x0f, 1 + 1 bytes)
        var fwStatus: UInt8 = 0xFF
        if let resp = i2cRead(dev: dev, reg: Self.ecCmdGetFwUpdateStatus, readLen: 2),
           resp.count >= 2, resp[0] == 1 {
            fwStatus = resp[1]
        }

        // 3. EC Dock Info (cmd 0x02, 1 + 0xb7 bytes)
        var components: [FirmwareComponent] = []
        if let infoResp = i2cRead(dev: dev, reg: Self.ecCmdGetDockInfo, readLen: 0xB8) {
            components = Self.parseDockInfo(infoResp)
        }

        // 4. EC Dock Data (cmd 0x03, 1 + 103 bytes)
        guard let dataResp = i2cRead(dev: dev, reg: Self.ecCmdGetDockData, readLen: 104) else {
            return nil
        }

        return Self.parseDockData(
            dataResp,
            hub2Version: hub2Ver,
            fwUpdateStatus: fwStatus,
            components: components
        )
    }

    private func hidTransaction(dev: IOHIDDevice, outReport: [UInt8]) -> [UInt8]? {
        let setRes = outReport.withUnsafeBytes { ptr -> IOReturn in
            guard let base = ptr.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                return kIOReturnBadArgument
            }
            return IOHIDDeviceSetReport(dev, kIOHIDReportTypeOutput, 0, base, outReport.count)
        }
        guard setRes == kIOReturnSuccess else { return nil }

        var inReport = [UInt8](repeating: 0, count: 192)
        var inLen: CFIndex = inReport.count
        let getRes = inReport.withUnsafeMutableBytes { ptr -> IOReturn in
            guard let base = ptr.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                return kIOReturnBadArgument
            }
            return IOHIDDeviceGetReport(dev, kIOHIDReportTypeInput, 0, base, &inLen)
        }
        guard getRes == kIOReturnSuccess else { return nil }
        return Array(inReport.prefix(max(0, inLen)))
    }

    private func i2cRead(dev: IOHIDDevice, reg: UInt32, readLen: UInt16) -> [UInt8]? {
        var cmd = [UInt8](repeating: 0, count: 192)
        cmd[0] = Self.hubCmdWriteData
        cmd[1] = Self.hubExtI2CRead
        cmd[2] = UInt8(reg & 0xFF)
        cmd[3] = UInt8((reg >> 8) & 0xFF)
        cmd[4] = UInt8((reg >> 16) & 0xFF)
        cmd[5] = UInt8((reg >> 24) & 0xFF)
        cmd[6] = UInt8(readLen & 0xFF)
        cmd[7] = UInt8((readLen >> 8) & 0xFF)
        cmd[8] = Self.i2cECAddress
        cmd[9] = 1         // regaddrlen
        cmd[10] = 0x00 | 0x80 // 250K | 0x80
        guard let resp = hidTransaction(dev: dev, outReport: cmd),
              resp.count >= Int(readLen) else {
            return nil
        }
        return Array(resp.prefix(Int(readLen)))
    }

    // MARK: - Pure Binary Parsers (Unit Testable)

    public static func parseDockInfo(_ raw: [UInt8]) -> [FirmwareComponent] {
        guard raw.count >= 4, raw[0] == 0xB7 else { return [] }
        let total = Int(raw[1])
        var result: [FirmwareComponent] = []
        for i in 0..<min(total, 20) {
            let off = 4 + i * 9
            guard off + 9 <= raw.count else { break }
            let loc = raw[off]
            let devType = raw[off + 1]
            let subType = raw[off + 2]
            let inst = raw[off + 4]
            let v0 = raw[off + 5], v1 = raw[off + 6], v2 = raw[off + 7], v3 = raw[off + 8]

            let locStr = (loc == 0) ? "Base" : "Cable Module"
            let (name, versionStr): (String, String) = {
                switch devType {
                case 0:
                    return ("Main EC (PIC32MX)", String(format: "%02x.%02x.%02x.%02x", v0, v1, v2, v3))
                case 1:
                    return ("Base PD Controller #\(inst + 1)", String(format: "%02x.%02x.%02x.%02x", v0, v1, v2, v3))
                case 2:
                    let label = (subType == 0) ? "Module PD Controller (Host)" : "Module PD Controller (Aux)"
                    return (label, String(format: "%02x.%02x.%02x.%02x", v0, v1, v2, v3))
                case 3:
                    let label = (subType == 0) ? "USB 3.1 Gen2 Hub (RTS5487)" : "USB 3.1 Gen1 Hub (RTS5413)"
                    return (label, String(format: "%02x.%02x", v2, v3))
                case 4:
                    return ("DisplayPort MST Hub (Synaptics)", String(format: "%02x.%02x.%02x", v1, v2, v3))
                case 5:
                    return ("Thunderbolt Controller (Titan Ridge)", String(format: "%02x.%02x", v2, v3))
                default:
                    return ("Device Type \(devType)", String(format: "%02x.%02x.%02x.%02x", v0, v1, v2, v3))
                }
            }()

            result.append(FirmwareComponent(
                id: "ec-\(i)-\(devType)-\(subType)-\(inst)",
                name: name,
                location: locStr,
                version: versionStr,
                rawType: devType,
                subType: subType,
                instance: inst
            ))
        }
        return result
    }

    public static func parseDockData(
        _ raw: [UInt8],
        hub2Version: String,
        fwUpdateStatus: UInt8,
        components: [FirmwareComponent]
    ) -> DockECInfo? {
        guard raw.count >= 104, raw[0] == 103 else { return nil }
        let d = Array(raw[1..<104])
        let dockConfig = d[0]
        let dockType = d[1]
        let psuWatts = Int(UInt16(d[2]) | (UInt16(d[3]) << 8))
        let moduleType = UInt16(d[4]) | (UInt16(d[5]) << 8)
        let boardId = UInt16(d[6]) | (UInt16(d[7]) << 8)
        let port0 = UInt16(d[8]) | (UInt16(d[9]) << 8)
        let port1 = UInt16(d[10]) | (UInt16(d[11]) << 8)
        let pkgVer = String(format: "%02x.%02x.%02x.%02x", d[15], d[14], d[13], d[12])

        let tagBytes = d[32..<39].prefix { $0 != 0 }
        let serviceTag = String(bytes: tagBytes, encoding: .ascii)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let nameBytes = d[39..<103].prefix { $0 != 0 }
        let marketingName = String(bytes: nameBytes, encoding: .ascii)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "WD19TB"

        let moduleName: String = {
            switch moduleType {
            case 1: return "45W (Thunderbolt)"
            case 2: return "45W (Generic)"
            case 3: return "130W (Thunderbolt 3)"
            case 4: return "130W (DisplayPort)"
            case 5: return "130W (Universal)"
            case 6: return "240W (Trinity)"
            case 7: return "210W (Dual USB-C)"
            case 8: return "130W (Thunderbolt 4 / USB4)"
            default: return "Module \(moduleType)"
            }
        }()

        return DockECInfo(
            marketingName: marketingName.isEmpty ? "WD19TB" : marketingName,
            serviceTag: serviceTag,
            dockType: dockType,
            dockConfiguration: dockConfig,
            powerSupplyWatts: psuWatts,
            moduleTypeCode: moduleType,
            moduleTypeName: moduleName,
            boardId: boardId,
            port0Status: port0,
            port1Status: port1,
            packageVersion: pkgVer,
            hub2Version: hub2Version,
            fwUpdateStatus: fwUpdateStatus,
            components: components
        )
    }
}
