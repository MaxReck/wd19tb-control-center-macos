import Foundation
import Testing
@testable import WD19TBKit

@Suite("WD19TBKit Parsers, DDC/CI & Config Tests")
struct WD19TBKitTests {

    @Test("Parse real WD19TB EC_CMD_GET_DOCK_DATA hex dump")
    func parseRealECData() throws {
        // 104-byte EC_CMD_GET_DOCK_DATA fixture modeled on a WD19TB (synthetic Service Tag TST1234, 180W PSU)
        let hex =
            "670004b4000300060041000000010103" +
            "01000000000000000000000000000000" +
            "00545354313233345744313954420000" +
            "00000000000000000000000000000000" +
            "00000000000000000000000000000000" +
            "00000000000000000000000000000000" +
            "0000000000000000"
        let bytes = hexToBytes(hex)
        #expect(bytes.count == 104)

        let ec = try #require(DockECService.parseDockData(
            bytes,
            hub2Version: "01.66",
            fwUpdateStatus: 1,
            components: []
        ))
        #expect(ec.marketingName == "WD19TB")
        #expect(ec.serviceTag == "TST1234")
        #expect(ec.powerSupplyWatts == 180)
        #expect(ec.moduleTypeCode == 3)
        #expect(ec.moduleTypeName == "130W (Thunderbolt 3)")
        #expect(ec.boardId == 6)
        #expect(ec.port0Status == 0x0041)
        #expect(ec.isThunderboltActive == true)
        #expect(ec.isDellCustomMode == false)
        #expect(ec.packageVersion == "01.03.01.01")
    }

    @Test("Parse real WD19TB EC_CMD_GET_DOCK_INFO 10 firmware components")
    func parseRealECInfo() {
        let hex =
            "b70a0009000000010001010016000100" +
            "00000000002900010000010000002900" +
            "01000002000000290102000303000000" +
            "29010202010000000008000300000000" +
            "00016600030100000000012500040100" +
            "0000050708010500030000006000" + String(repeating: "ff", count: 90)
        let bytes = hexToBytes(hex)
        let comps = DockECService.parseDockInfo(bytes)
        #expect(comps.count == 10)
        #expect(comps[0].name == "Main EC (PIC32MX)")
        #expect(comps[0].version == "01.01.00.16")
        #expect(comps[6].name == "USB 3.1 Gen2 Hub (RTS5487)")
        #expect(comps[6].version == "01.66")
        #expect(comps[7].name == "USB 3.1 Gen1 Hub (RTS5413)")
        #expect(comps[7].version == "01.25")
        #expect(comps[8].name == "DisplayPort MST Hub (Synaptics)")
        #expect(comps[8].version == "05.07.08")
        #expect(comps[9].name == "Thunderbolt Controller (Titan Ridge)")
        #expect(comps[9].version == "60.00")
    }

    @Test("DDC/CI VCP Get/Set packet framing and checksum validation")
    func ddcPacketFraming() throws {
        let getPkt = DDCDisplayService.buildGetVCPPacket(vcp: 0x10)
        #expect(getPkt == [0x82, 0x01, 0x10, 0x6E ^ 0x51 ^ 0x82 ^ 0x01 ^ 0x10])

        let setPkt = DDCDisplayService.buildSetVCPPacket(vcp: 0x10, value: 75)
        #expect(setPkt.count == 6)
        #expect(setPkt[0] == 0x84)
        #expect(setPkt[2] == 0x10)
        #expect(setPkt[3] == 0x00)
        #expect(setPkt[4] == 75)
        #expect(setPkt[5] == (0x6E ^ 0x51 ^ 0x84 ^ 0x03 ^ 0x10 ^ 0x00 ^ 75))

        // Build valid MCCS VCP reply: Brightness cur=64, max=100
        var reply: [UInt8] = [0x6E, 0x88, 0x02, 0x00, 0x10, 0x00, 0x00, 100, 0x00, 64, 0x00]
        var chk: UInt8 = 0x50
        for i in 0..<10 { chk ^= reply[i] }
        reply[10] = chk

        let parsed = try #require(DDCDisplayService.parseGetVCPReply(reply, expectedVCP: 0x10))
        #expect(parsed.current == 64)
        #expect(parsed.max == 100)

        // Corrupted checksum must be rejected
        reply[10] ^= 0xFF
        #expect(DDCDisplayService.parseGetVCPReply(reply, expectedVCP: 0x10) == nil)
    }

    @Test("DockConfig JSON round-trip matches C daemon schema keys")
    func configJsonRoundTrip() throws {
        var cfg = DockConfig()
        cfg.button.shortPressAwake = .displaySleep
        cfg.button.doublePressEnabled = true
        cfg.button.doublePressAction = .toggleMute
        cfg.button.longPressMs = 1500
        cfg.button.customShortcuts.doublePress = "Work Focus"
        cfg.automations.autoAudioSwitch = true
        cfg.automations.dockAudioOutputUID = "Realtek-UID"

        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try enc.encode(cfg)
        let str = try #require(String(data: data, encoding: .utf8))
        #expect(str.contains("\"short_press_awake\""))
        #expect(str.contains("\"double_press_enabled\""))
        #expect(str.contains("\"long_press_ms\""))
        #expect(str.contains("\"custom_shortcuts\""))

        let decoded = try JSONDecoder().decode(DockConfig.self, from: data)
        #expect(decoded == cfg)
    }

    @Test("Live read-only hardware integration probe (when WD19TB attached)")
    func liveHardwareProbe() {
        let ec = DockECService().readECInfo()
        let host = HostTelemetryService()
        let pwr = host.readPowerTelemetry()
        let usb = host.readDockUSBTree()
        let tbt = host.readThunderboltInfo()
        let audioNet = AudioNetworkUndockService()
        let audio = audioNet.listAudioDevices()
        let eth = audioNet.readDockEthernetInterfaces()
        let vols = audioNet.listDockMountedVolumes()
        let displays = DDCDisplayService().scanDisplaysSync(probeDDC: true)

        print("LIVE EC:", ec?.marketingName ?? "nil", "tag:", ec?.serviceTag ?? "-", "psu:", ec?.powerSupplyWatts ?? 0, "comps:", ec?.components.count ?? 0)
        print("LIVE PWR:", pwr.adapterWatts, "W max,", String(format: "%.2fW live, %.2fV, batt %d%%", pwr.liveSystemPowerW, pwr.liveVoltageV, pwr.batteryPercent))
        print("LIVE TBT:", tbt.connected, tbt.deviceName, tbt.upstreamSpeed, "NVM:", tbt.nvmFirmwareVersion)
        print("LIVE USB root hubs:", usb.count)
        print("LIVE AUDIO devices:", audio.count, "dock-related:", audio.filter { $0.isDockRelated }.count)
        print("LIVE ETH dock NICs:", eth.map { "\($0.bsdName)(\($0.friendlyName), active=\($0.linkActive), mac=\($0.macAddress))" })
        print("LIVE VOLS on dock:", vols.count)
        for d in displays {
            print("LIVE DISP:", d.name, d.resolutionLabel, "builtin=\(d.isBuiltIn)", "ddcAvail=\(d.ddcAvailable)", "ddcResp=\(d.ddcResponsive)", "B=\(d.brightness)/\(d.maxBrightness)", "C=\(d.contrast)/\(d.maxContrast)", "In=0x\(String(d.inputSource, radix: 16))", "loc=\(d.avServiceLocation)")
        }

        // Non-destructive assertions valid on any Mac (docked or undocked)
        #expect(!displays.isEmpty)
        #expect(!audio.isEmpty)
        if let ec {
            #expect(ec.powerSupplyWatts > 0)
            #expect(!ec.components.isEmpty)
        }
    }

    private func hexToBytes(_ hex: String) -> [UInt8] {
        var out: [UInt8] = []
        var idx = hex.startIndex
        while idx < hex.endIndex {
            let next = hex.index(idx, offsetBy: 2)
            if let b = UInt8(hex[idx..<next], radix: 16) {
                out.append(b)
            }
            idx = next
        }
        return out
    }
}
