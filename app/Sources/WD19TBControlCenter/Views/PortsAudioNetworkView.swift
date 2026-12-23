import SwiftUI
import WD19TBKit

struct PortsAudioNetworkView: View {
    @Bindable var state: AppState
    @State private var subTab: Int = 0

    var body: some View {
        VStack(spacing: 0) {
            Picker("Subsystem", selection: $subTab) {
                Text("Thunderbolt & USB").tag(0)
                Text("Audio Routing").tag(1)
                Text("Ethernet & LAN").tag(2)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 22)
            .padding(.top, 16)
            .padding(.bottom, 8)

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if subTab == 0 {
                        thunderboltAndUSBSection
                    } else if subTab == 1 {
                        audioSection
                    } else {
                        ethernetSection
                    }
                }
                .padding(22)
            }
        }
        .navigationTitle("Ports, Audio & LAN")
    }

    // MARK: - Thunderbolt & USB

    @ViewBuilder
    private var thunderboltAndUSBSection: some View {
        // Thunderbolt 3 Link Summary
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Thunderbolt 3 Link", systemImage: "bolt.horizontal.fill")
                    .font(.headline)
                Spacer()
                Text(state.thunderbolt.connected ? state.thunderbolt.upstreamSpeed : "Not Connected")
                    .font(.caption.bold())
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background((state.thunderbolt.connected ? Color.blue : Color.secondary).opacity(0.18), in: Capsule())
                    .foregroundStyle(state.thunderbolt.connected ? Color.blue : Color.secondary)
            }

            if state.thunderbolt.connected {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                    kvBox("Mode", state.thunderbolt.mode)
                    kvBox("Mac Port", state.thunderbolt.receptaclePort)
                    kvBox("Dock UID", state.thunderbolt.uid)
                    kvBox("TBT NVM Firmware", state.thunderbolt.nvmFirmwareVersion)
                    kvBox("Link Controller FW", state.thunderbolt.linkControllerVersion)
                    kvBox("Downstream TBT Port", state.thunderbolt.downstreamConnected ? "Connected (\(state.thunderbolt.downstreamSpeed))" : "Open (\(state.thunderbolt.downstreamSpeed))")
                }
            } else {
                Text("No Thunderbolt link detected for Dell WD19TB.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 14, style: .continuous))

        // Safe Undock — Mounted Dock Volumes
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Mounted Storage on Dock Bus", systemImage: "externaldrive.fill")
                    .font(.headline)
                Spacer()
                Button {
                    state.safeUndock()
                } label: {
                    Label("Safe Undock (Eject All)", systemImage: "eject.fill")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }

            if state.dockVolumes.isEmpty {
                Text("No external drives are currently mounted on the dock's USB/Thunderbolt bus — safe to unplug anytime.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(state.dockVolumes) { vol in
                    HStack {
                        Image(systemName: "externaldrive.connected.to.line.below.fill")
                            .foregroundStyle(.orange)
                        VStack(alignment: .leading) {
                            Text(vol.name).font(.subheadline.weight(.medium))
                            Text("\(vol.mountPath)  •  \(vol.bsdName)")
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .padding(10)
                    .background(.background.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
                }
            }
        }
        .padding(16)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 14, style: .continuous))

        // USB Port Topology Tree
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Dock USB Topology (\(state.totalDockUSBDevices) Connected Devices)", systemImage: "point.3.connected.trianglepath.dotted")
                    .font(.headline)
                Spacer()
                Button("Refresh Tree") {
                    state.refreshAll()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            if state.usbTree.isEmpty {
                Text("No USB hubs detected under the Thunderbolt XHCI controller.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(state.usbTree) { node in
                    USBNodeRow(node: node, depth: 0)
                }
            }
        }
        .padding(16)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    // MARK: - Audio Routing

    @ViewBuilder
    private var audioSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Audio Output Devices (Dock 3.5mm, DisplayPort & System)", systemImage: "hifispeaker.fill")
                .font(.headline)
            ForEach(state.audioDevices.filter { $0.hasOutput }) { dev in
                audioCard(dev, isInput: false)
            }
        }
        .padding(16)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 14, style: .continuous))

        VStack(alignment: .leading, spacing: 12) {
            Label("Audio Input Devices (Microphones & Dock Headset Mic)", systemImage: "mic.fill")
                .font(.headline)
            ForEach(state.audioDevices.filter { $0.hasInput }) { dev in
                audioCard(dev, isInput: true)
            }
        }
        .padding(16)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func audioCard(_ dev: AudioDeviceInfo, isInput: Bool) -> some View {
        let isDefault = isInput ? dev.isDefaultInput : dev.isDefaultOutput
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button {
                    state.setDefaultAudio(device: dev, isInput: isInput)
                } label: {
                    Image(systemName: isDefault ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(isDefault ? Color.accentColor : Color.secondary)
                }
                .buttonStyle(.plain)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(dev.name)
                            .font(.subheadline.weight(.semibold))
                        if dev.isDockRelated {
                            Text("Dock / External")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.blue.opacity(0.16), in: Capsule())
                                .foregroundStyle(.blue)
                        }
                    }
                    Text("\(dev.transportLabel)  •  \(Int(dev.sampleRateHz)) Hz")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Button {
                    state.toggleAudioMute(device: dev, isInput: isInput)
                } label: {
                    Image(systemName: dev.isMuted ? "speaker.slash.fill" : (isInput ? "mic.fill" : "speaker.wave.2.fill"))
                        .foregroundStyle(dev.isMuted ? Color.red : Color.primary)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            HStack {
                Slider(
                    value: Binding(
                        get: { Double(dev.volume) },
                        set: { state.setAudioVolume(device: dev, isInput: isInput, volume: Float($0)) }
                    ),
                    in: 0...1
                )
                Text("\(Int((dev.volume * 100).rounded()))%")
                    .font(.caption.monospacedDigit())
                    .frame(width: 38, alignment: .trailing)
            }
        }
        .padding(12)
        .background(.background.opacity(0.55), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    // MARK: - Ethernet & LAN

    @ViewBuilder
    private var ethernetSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Dock & Downstream Gigabit Ethernet Interfaces", systemImage: "network")
                    .font(.headline)
                Spacer()
                Toggle("Auto-Disable Wi-Fi when Ethernet Active", isOn: $state.config.automations.autoDisableWiFiOnDockEthernet)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .onChange(of: state.config.automations.autoDisableWiFiOnDockEthernet) { _, _ in
                        state.saveConfig()
                    }
            }

            if state.ethernetInterfaces.isEmpty {
                Text("No Ethernet adapters detected on the WD19TB Thunderbolt bus.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(state.ethernetInterfaces) { eth in
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Image(systemName: eth.linkActive ? "network" : "network.slash")
                                .font(.title2)
                                .foregroundStyle(eth.linkActive ? Color.green : Color.secondary)
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 8) {
                                    Text(eth.friendlyName)
                                        .font(.subheadline.bold())
                                    Text(eth.bsdName)
                                        .font(.caption.monospaced())
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Color.secondary.opacity(0.16), in: Capsule())
                                }
                                Text("\(eth.mediaDescription)  •  MAC \(eth.macAddress)")
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Renew DHCP") {
                                state.renewDHCP(bsdName: eth.bsdName)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }

                        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                            kvBox("IPv4", eth.ipv4.isEmpty ? "—" : eth.ipv4)
                            kvBox("RX Rate", formatRate(eth.rxBytesPerSec))
                            kvBox("TX Rate", formatRate(eth.txBytesPerSec))
                            kvBox("Total Transfer", "\(formatBytes(eth.totalRxBytes)) ↓ / \(formatBytes(eth.totalTxBytes)) ↑")
                        }
                    }
                    .padding(14)
                    .background(.background.opacity(0.55), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
            }
        }
        .padding(16)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func kvBox(_ key: String, _ val: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(key)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(val)
                .font(.caption.weight(.medium).monospacedDigit())
                .lineLimit(1)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background.opacity(0.45), in: RoundedRectangle(cornerRadius: 8))
    }

    private func formatRate(_ bps: Double) -> String {
        if bps >= 1_000_000 { return String(format: "%.1f MB/s", bps / 1_000_000) }
        if bps >= 1_000 { return String(format: "%.1f KB/s", bps / 1_000) }
        return String(format: "%.0f B/s", bps)
    }

    private func formatBytes(_ bytes: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(min(bytes, UInt64(Int64.max))), countStyle: .binary)
    }
}

private struct USBNodeRow: View {
    let node: USBDeviceNode
    let depth: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Image(systemName: node.isHub ? "point.3.connected.trianglepath.dotted" : "cable.connector")
                    .font(.caption)
                    .foregroundStyle(node.isHub ? .blue : .teal)
                    .frame(width: 18)

                Text(node.name)
                    .font(.callout.weight(node.isHub ? .semibold : .regular))
                Text(node.vidPidHex)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)

                Spacer()

                if node.allocatedMilliamps > 0 {
                    Text(String(format: "%d mA (%.1fW)", node.allocatedMilliamps, node.allocatedWatts))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                Text(node.speedLabel)
                    .font(.caption2.weight(.medium))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(speedColor(node.speedLabel).opacity(0.16), in: Capsule())
                    .foregroundStyle(speedColor(node.speedLabel))
            }
            .padding(.vertical, 5)
            .padding(.horizontal, 10)
            .padding(.leading, CGFloat(depth * 18))
            .background(.background.opacity(node.isHub ? 0.55 : 0.35), in: RoundedRectangle(cornerRadius: 8))

            ForEach(node.children) { child in
                USBNodeRow(node: child, depth: depth + 1)
            }
        }
    }

    private func speedColor(_ s: String) -> Color {
        if s.contains("10 Gb/s") { return .purple }
        if s.contains("5 Gb/s") { return .blue }
        if s.contains("480") { return .teal }
        return .secondary
    }
}
