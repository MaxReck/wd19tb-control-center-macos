import CDDCBridge
import CoreGraphics
import Foundation
import IOKit

/// Controls external displays connected through the WD19TB dock via Apple Silicon
/// `DCPAVServiceProxy` (`IOAVService` DDC/CI over DisplayPort AUX I2C) and `CoreGraphics`.
public final class DDCDisplayService: @unchecked Sendable {
    public static let vcpBrightness: UInt8 = 0x10
    public static let vcpContrast: UInt8 = 0x12
    public static let vcpInputSource: UInt8 = 0x60
    public static let vcpPowerMode: UInt8 = 0xD6

    private static let ddcChipAddress: UInt32 = 0x37
    private static let ddcDataAddress: UInt32 = 0x51

    private let ddcQueue = DispatchQueue(label: "com.local.wd19tb.ddc", qos: .userInitiated)
    private var avServices: [UInt32: WDAVHandle] = [:]

    public init() {}

    deinit {
        for (_, h) in avServices {
            wd_avservice_release(h)
        }
        avServices.removeAll()
    }

    // MARK: - Pure DDC/CI Packet Framing & Parsing (Unit Testable)

    public static func buildGetVCPPacket(vcp: UInt8) -> [UInt8] {
        var packet: [UInt8] = [0x82, 0x01, vcp, 0x00]
        var chk: UInt8 = 0x6E ^ 0x51
        for i in 0..<3 { chk ^= packet[i] }
        packet[3] = chk
        return packet
    }

    public static func buildSetVCPPacket(vcp: UInt8, value: UInt16) -> [UInt8] {
        let hi = UInt8((value >> 8) & 0xFF)
        let lo = UInt8(value & 0xFF)
        var packet: [UInt8] = [0x84, 0x03, vcp, hi, lo, 0x00]
        var chk: UInt8 = 0x6E ^ 0x51
        for i in 0..<5 { chk ^= packet[i] }
        packet[5] = chk
        return packet
    }

    public static func parseGetVCPReply(_ reply: [UInt8], expectedVCP: UInt8) -> (current: Int, max: Int)? {
        guard reply.count >= 11 else { return nil }
        guard reply[0] == 0x6E, reply[2] == 0x02, reply[3] == 0x00, reply[4] == expectedVCP else {
            return nil
        }
        // Standard MCCS DDC/CI reply checksum: 0x50 ^ reply[0..9] == reply[10]
        var chk: UInt8 = 0x50
        for i in 0..<10 { chk ^= reply[i] }
        guard chk == reply[10] else { return nil }

        let maxVal = (Int(reply[6]) << 8) | Int(reply[7])
        let curVal = (Int(reply[8]) << 8) | Int(reply[9])
        return (curVal, maxVal)
    }

    // MARK: - Display Discovery & DCPAVServiceProxy Matching

    private struct AVProxyCandidate {
        let dispKey: String
        let location: String
        let productName: String
        let productID: UInt32
        let avRef: WDAVHandle
    }

    private func discoverAVProxies() -> [AVProxyCandidate] {
        guard wd_ddc_supported() else { return [] }

        // 1. Collect IOMobileFramebufferShim metadata keyed by ancestor disp name (e.g., "dispext0")
        var fbMeta: [String: (name: String, productID: UInt32)] = [:]
        var fbIter: io_iterator_t = 0
        if IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOMobileFramebufferShim"), &fbIter) == KERN_SUCCESS {
            defer { IOObjectRelease(fbIter) }
            while true {
                let fb = IOIteratorNext(fbIter)
                if fb == IO_OBJECT_NULL { break }
                defer { IOObjectRelease(fb) }

                let key = findDispKey(for: fb)
                var propsRef: Unmanaged<CFMutableDictionary>?
                if IORegistryEntryCreateCFProperties(fb, &propsRef, kCFAllocatorDefault, 0) == KERN_SUCCESS,
                   let dict = propsRef?.takeRetainedValue() as? [String: Any],
                   let attrs = dict["DisplayAttributes"] as? [String: Any],
                   let prod = attrs["ProductAttributes"] as? [String: Any] {
                    let pname = (prod["ProductName"] as? String) ?? ""
                    let pid = UInt32(truncatingIfNeeded: (prod["ProductID"] as? NSNumber)?.uint64Value ?? 0)
                    if !key.isEmpty && (!pname.isEmpty || pid != 0) {
                        fbMeta[key] = (pname, pid)
                    }
                }
            }
        }

        // 2. Enumerate external DCPAVServiceProxy instances
        var candidates: [AVProxyCandidate] = []
        var iter: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("DCPAVServiceProxy"), &iter) == KERN_SUCCESS else {
            return []
        }
        defer { IOObjectRelease(iter) }

        while true {
            let svc = IOIteratorNext(iter)
            if svc == IO_OBJECT_NULL { break }
            defer { IOObjectRelease(svc) }

            let loc = (IORegistryEntryCreateCFProperty(svc, "Location" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String) ?? ""
            guard loc == "External" else { continue }

            let key = findDispKey(for: svc)
            guard let av = wd_avservice_create(svc) else { continue }
            let meta = fbMeta[key]
            candidates.append(AVProxyCandidate(
                dispKey: key,
                location: loc,
                productName: meta?.name ?? "",
                productID: meta?.productID ?? 0,
                avRef: av
            ))
        }
        return candidates
    }

    private func findDispKey(for entry: io_registry_entry_t) -> String {
        var cur = entry
        IOObjectRetain(cur)
        defer { IOObjectRelease(cur) }
        for _ in 0..<8 {
            var nameBuf = [CChar](repeating: 0, count: 128)
            _ = IORegistryEntryGetName(cur, &nameBuf)
            let name = String(decoding: nameBuf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            if name.hasPrefix("dispext") {
                if let colon = name.firstIndex(of: ":") {
                    return String(name[..<colon])
                }
                return name
            }
            var parent: io_registry_entry_t = IO_OBJECT_NULL
            if IORegistryEntryGetParentEntry(cur, kIOServicePlane, &parent) != KERN_SUCCESS || parent == IO_OBJECT_NULL {
                break
            }
            IOObjectRelease(cur)
            cur = parent
        }
        return ""
    }

    private func framebufferNamesByProductID() -> [UInt32: String] {
        var map: [UInt32: String] = [:]
        var iter: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOMobileFramebufferShim"), &iter) == KERN_SUCCESS else {
            return map
        }
        defer { IOObjectRelease(iter) }
        while true {
            let fb = IOIteratorNext(iter)
            if fb == IO_OBJECT_NULL { break }
            defer { IOObjectRelease(fb) }
            var propsRef: Unmanaged<CFMutableDictionary>?
            if IORegistryEntryCreateCFProperties(fb, &propsRef, kCFAllocatorDefault, 0) == KERN_SUCCESS,
               let dict = propsRef?.takeRetainedValue() as? [String: Any],
               let attrs = dict["DisplayAttributes"] as? [String: Any],
               let prod = attrs["ProductAttributes"] as? [String: Any],
               let pname = prod["ProductName"] as? String,
               let pidNum = (prod["ProductID"] as? NSNumber)?.uint64Value, pidNum != 0 {
                map[UInt32(truncatingIfNeeded: pidNum)] = pname
            }
        }
        return map
    }

    public func scanDisplays(probeDDC: Bool = true, completion: @escaping @Sendable ([ExternalDisplayInfo]) -> Void) {
        ddcQueue.async { [weak self] in
            guard let self else { return }
            let result = self.scanDisplaysSync(probeDDC: probeDDC)
            completion(result)
        }
    }

    public func scanDisplaysSync(probeDDC: Bool = true) -> [ExternalDisplayInfo] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(16, &ids, &count) == .success else { return [] }

        let namesByPID = framebufferNamesByProductID()
        var proxies = discoverAVProxies()
        var newAvMap: [UInt32: WDAVHandle] = [:]
        var displays: [ExternalDisplayInfo] = []

        for i in 0..<Int(count) {
            let did = ids[i]
            let isBuiltIn = CGDisplayIsBuiltin(did) != 0
            let isAsleep = CGDisplayIsAsleep(did) != 0
            let modelNum = CGDisplayModelNumber(did)
            let mode = CGDisplayCopyDisplayMode(did)
            let width = mode?.width ?? Int(CGDisplayPixelsWide(did))
            let height = mode?.height ?? Int(CGDisplayPixelsHigh(did))
            let refresh = mode?.refreshRate ?? 0

            var name: String = isBuiltIn ? "Built-in Liquid Retina XDR" : (namesByPID[modelNum] ?? "External Display \(i + 1)")
            var avRef: WDAVHandle?
            var avLoc = ""

            if !isBuiltIn {
                if let idx = proxies.firstIndex(where: { $0.productID != 0 && $0.productID == modelNum }) {
                    let match = proxies.remove(at: idx)
                    avRef = match.avRef
                    avLoc = match.dispKey
                    if !match.productName.isEmpty { name = match.productName }
                } else if !proxies.isEmpty {
                    let fallback = proxies.removeFirst()
                    avRef = fallback.avRef
                    avLoc = fallback.dispKey
                    if !fallback.productName.isEmpty && namesByPID[modelNum] == nil {
                        name = fallback.productName
                    }
                }
            }

            var ddcResponsive = false
            var brightness = 50
            var maxBrightness = 100
            var contrast = 50
            var maxContrast = 100
            var inputSource: UInt16 = 0

            if let av = avRef {
                newAvMap[did] = av
                if probeDDC && !isAsleep {
                    if let b = readVCP(av: av, vcp: Self.vcpBrightness) {
                        brightness = b.current
                        maxBrightness = max(1, b.max)
                        ddcResponsive = true
                    }
                    if let c = readVCP(av: av, vcp: Self.vcpContrast) {
                        contrast = c.current
                        maxContrast = max(1, c.max)
                        ddcResponsive = true
                    }
                    if let inp = readVCP(av: av, vcp: Self.vcpInputSource) {
                        inputSource = UInt16(inp.current & 0xFF)
                    }
                }
            }

            displays.append(ExternalDisplayInfo(
                id: did,
                name: name,
                width: width,
                height: height,
                refreshRateHz: refresh,
                isBuiltIn: isBuiltIn,
                isAsleep: isAsleep,
                ddcAvailable: avRef != nil,
                ddcResponsive: ddcResponsive,
                brightness: brightness,
                maxBrightness: maxBrightness,
                contrast: contrast,
                maxContrast: maxContrast,
                inputSource: inputSource,
                avServiceLocation: avLoc
            ))
        }

        for leftover in proxies {
            wd_avservice_release(leftover.avRef)
        }
        for (_, oldHandle) in self.avServices {
            wd_avservice_release(oldHandle)
        }
        self.avServices = newAvMap
        return displays
    }

    public func setBrightness(displayID: UInt32, value: Int, completion: (@Sendable (Bool) -> Void)? = nil) {
        let clamped = UInt16(max(0, min(100, value)))
        ddcQueue.async { [weak self] in
            guard let self, let av = self.avServices[displayID] else {
                completion?(false)
                return
            }
            let ok = self.writeVCP(av: av, vcp: Self.vcpBrightness, value: clamped)
            completion?(ok)
        }
    }

    public func setContrast(displayID: UInt32, value: Int, completion: (@Sendable (Bool) -> Void)? = nil) {
        let clamped = UInt16(max(0, min(100, value)))
        ddcQueue.async { [weak self] in
            guard let self, let av = self.avServices[displayID] else {
                completion?(false)
                return
            }
            let ok = self.writeVCP(av: av, vcp: Self.vcpContrast, value: clamped)
            completion?(ok)
        }
    }

    public func setInputSource(displayID: UInt32, input: MonitorInputSource, completion: (@Sendable (Bool) -> Void)? = nil) {
        ddcQueue.async { [weak self] in
            guard let self, let av = self.avServices[displayID] else {
                completion?(false)
                return
            }
            let ok = self.writeVCP(av: av, vcp: Self.vcpInputSource, value: input.rawValue)
            completion?(ok)
        }
    }

    public func setMonitorStandby(displayID: UInt32, completion: (@Sendable (Bool) -> Void)? = nil) {
        ddcQueue.async { [weak self] in
            guard let self, let av = self.avServices[displayID] else {
                completion?(false)
                return
            }
            // VCP 0xD6 = 0x04 (DPMS Standby / Off)
            let ok = self.writeVCP(av: av, vcp: Self.vcpPowerMode, value: 0x04)
            completion?(ok)
        }
    }

    private func readVCP(av: WDAVHandle, vcp: UInt8) -> (current: Int, max: Int)? {
        let packet = Self.buildGetVCPPacket(vcp: vcp)
        for _ in 0..<2 {
            let wr = packet.withUnsafeBufferPointer { ptr -> IOReturn in
                guard let base = ptr.baseAddress else { return kIOReturnBadArgument }
                return wd_avservice_write_i2c(av, Self.ddcChipAddress, Self.ddcDataAddress, base, UInt32(packet.count))
            }
            guard wr == kIOReturnSuccess else {
                usleep(25_000)
                continue
            }
            for _ in 0..<5 {
                usleep(50_000)
                var reply = [UInt8](repeating: 0, count: 12)
                let replyLen = UInt32(reply.count)
                let rd = reply.withUnsafeMutableBufferPointer { ptr -> IOReturn in
                    guard let base = ptr.baseAddress else { return kIOReturnBadArgument }
                    return wd_avservice_read_i2c(av, Self.ddcChipAddress, 0x00, base, replyLen)
                }
                if rd == kIOReturnSuccess, let parsed = Self.parseGetVCPReply(reply, expectedVCP: vcp) {
                    return parsed
                }
            }
        }
        return nil
    }

    private func writeVCP(av: WDAVHandle, vcp: UInt8, value: UInt16) -> Bool {
        let packet = Self.buildSetVCPPacket(vcp: vcp, value: value)
        var succeeded = false
        for _ in 0..<2 {
            let wr = packet.withUnsafeBufferPointer { ptr -> IOReturn in
                guard let base = ptr.baseAddress else { return kIOReturnBadArgument }
                return wd_avservice_write_i2c(av, Self.ddcChipAddress, Self.ddcDataAddress, base, UInt32(packet.count))
            }
            if wr == kIOReturnSuccess {
                succeeded = true
            }
            usleep(12_000)
        }
        return succeeded
    }
}
