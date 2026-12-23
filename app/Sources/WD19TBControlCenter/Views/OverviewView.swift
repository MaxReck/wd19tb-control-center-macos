import Charts
import SwiftUI
import WD19TBKit

struct OverviewView: View {
    @Bindable var state: AppState

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                // Hero Dock Card
                HStack(spacing: 16) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(
                                LinearGradient(
                                    colors: state.isDockConnected
                                        ? [Color.accentColor.opacity(0.28), Color.blue.opacity(0.10)]
                                        : [Color.secondary.opacity(0.2), Color.secondary.opacity(0.08)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                            .frame(width: 64, height: 64)
                        Image(systemName: state.isDockConnected ? "dock.rectangle" : "bolt.slash")
                            .font(.system(size: 28, weight: .medium))
                            .foregroundStyle(state.isDockConnected ? Color.accentColor : Color.secondary)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text("Dell \(state.dockName) Thunderbolt Dock")
                                .font(.title2.bold())
                            statusBadge(
                                text: state.isDockConnected ? "Connected" : "Undocked",
                                color: state.isDockConnected ? .green : .orange
                            )
                            if let ec = state.ecInfo, ec.isThunderboltActive {
                                statusBadge(text: state.thunderbolt.upstreamSpeed.isEmpty ? "40 Gb/s TBT3" : state.thunderbolt.upstreamSpeed, color: .blue)
                            }
                        }

                        HStack(spacing: 14) {
                            if let ec = state.ecInfo {
                                Label("Tag: \(ec.serviceTag)", systemImage: "barcode")
                                Label("Module: \(ec.moduleTypeName)", systemImage: "cable.connector")
                                Label("Pkg FW: \(ec.packageVersion)", systemImage: "cpu")
                            } else {
                                Text("Plug in your Dell WD19TB via Thunderbolt to view live EC and PD telemetry.")
                            }
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }

                    Spacer()

                    VStack(alignment: .trailing, spacing: 8) {
                        Button {
                            state.triggerDaemonAction(.lockAndDisplaySleep)
                        } label: {
                            Label("Sleep Displays", systemImage: "lock.display")
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.regular)

                        Button {
                            state.safeUndock()
                        } label: {
                            Label("Safe Undock (\(state.dockVolumes.count))", systemImage: "eject.fill")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
                .padding(18)
                .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 16, style: .continuous))

                // Power Flow & Live Sparkline Card
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Label("Live Power Flow", systemImage: "bolt.fill")
                            .font(.headline)
                        if state.hostPower.isRealTimeSMC {
                            statusBadge(text: "Real-Time SMC", color: .green)
                        }
                        Spacer()
                        Text(String(format: "%.2f V  •  %.2f A  •  %.1f W Mac in", state.hostPower.liveVoltageV, state.hostPower.liveCurrentA, state.hostPower.liveSystemPowerW))
                            .font(.callout.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }

                    // 4-Node Power Flow Diagram
                    HStack(spacing: 10) {
                        flowNode(
                            title: "AC Brick",
                            value: state.ecInfo != nil ? "\(state.ecInfo!.powerSupplyWatts)W" : "—",
                            subtitle: "Dell Barrel PSU",
                            icon: "powerplug.fill",
                            tint: .orange
                        )
                        Image(systemName: "arrow.right")
                            .foregroundStyle(.secondary)
                        flowNode(
                            title: "MacBook Pro PD",
                            value: String(format: "%.1fW live", state.hostPower.liveSystemPowerW),
                            subtitle: "\(state.hostPower.adapterWatts)W cap • \(state.hostPower.batteryPercent)% batt",
                            icon: "laptopcomputer",
                            tint: .green
                        )
                        Image(systemName: "arrow.right")
                            .foregroundStyle(.secondary)
                        let rearPort = state.daemonSnapshot?.ports.first(where: { $0.addr == 0 })
                        flowNode(
                            title: "Rear TBT / USB-C",
                            value: rearPort != nil ? String(format: "%.0fW PD", rearPort!.activePdo.watts) : "15W Cap",
                            subtitle: (rearPort?.dpConfigured ?? false) ? "DP Alt-Mode Active" : ((rearPort?.plugPresent ?? false) ? "Device Connected" : "Available"),
                            icon: "cable.connector.horizontal",
                            tint: .blue
                        )
                        Image(systemName: "arrow.right")
                            .foregroundStyle(.secondary)
                        flowNode(
                            title: "Dock USB Bus",
                            value: String(format: "%.1fW alloc", state.totalDockUSBAllocatedWatts),
                            subtitle: "\(state.totalDockUSBDevices) device(s) • \(state.totalDockUSBAllocatedMa) mA",
                            icon: "cpu.fill",
                            tint: .teal
                        )
                    }

                    if state.powerHistory.count > 1 {
                        Chart(state.powerHistory) { sample in
                            AreaMark(
                                x: .value("Time", sample.timestamp),
                                y: .value("Watts", sample.systemPowerWatts)
                            )
                            .foregroundStyle(LinearGradient(colors: [.green.opacity(0.35), .green.opacity(0.02)], startPoint: .top, endPoint: .bottom))
                            .interpolationMethod(.catmullRom)

                            LineMark(
                                x: .value("Time", sample.timestamp),
                                y: .value("Watts", sample.systemPowerWatts)
                            )
                            .foregroundStyle(.green)
                            .lineStyle(StrokeStyle(lineWidth: 2))
                            .interpolationMethod(.catmullRom)
                        }
                        .chartXAxis(.hidden)
                        .chartYAxisLabel("W")
                        .frame(height: 110)
                    }
                }
                .padding(18)
                .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 16, style: .continuous))

                // Interactive Bento Grid
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 14) {
                    bentoTile(
                        title: "Power Button",
                        value: state.daemonConnected ? (state.config.button.enabled ? "Active" : "Paused") : "Daemon Offline",
                        subtitle: "Tap: \(state.config.button.shortPressAwake.displayName)",
                        icon: "power.circle.fill",
                        tint: state.isButtonPressed ? .green : (state.daemonConnected ? .blue : .red)
                    ) {
                        state.selectedSection = .powerButton
                    }

                    let extCount = state.displays.filter { !$0.isBuiltIn }.count
                    let ddcCount = state.displays.filter { !$0.isBuiltIn && $0.ddcResponsive }.count
                    bentoTile(
                        title: "External Displays",
                        value: "\(extCount) Connected",
                        subtitle: ddcCount > 0 ? "\(ddcCount) DDC/CI ready" : "Click to adjust monitors",
                        icon: "display.2",
                        tint: .purple
                    ) {
                        state.selectedSection = .displays
                    }

                    bentoTile(
                        title: "USB Peripherals",
                        value: "\(state.totalDockUSBDevices) Devices",
                        subtitle: state.dockVolumes.isEmpty ? "No mounted drives" : "\(state.dockVolumes.count) drive(s) mounted",
                        icon: "cpu.fill",
                        tint: .teal
                    ) {
                        state.selectedSection = .portsAudioNet
                    }

                    let activeEth = state.ethernetInterfaces.first(where: { $0.linkActive })
                    bentoTile(
                        title: "Dock Ethernet",
                        value: activeEth != nil ? "\(activeEth!.speedMbps) Mbps" : "No Cable",
                        subtitle: "\(state.ethernetInterfaces.count) NIC(s) on dock bus",
                        icon: "network",
                        tint: activeEth != nil ? .green : .secondary
                    ) {
                        state.selectedSection = .portsAudioNet
                    }

                    let defOut = state.audioDevices.first(where: { $0.isDefaultOutput })
                    bentoTile(
                        title: "Audio Output",
                        value: defOut?.name ?? "Default",
                        subtitle: defOut != nil ? "\(defOut!.transportLabel) • \(Int(defOut!.volume * 100))%" : "CoreAudio",
                        icon: "hifispeaker.fill",
                        tint: .pink
                    ) {
                        state.selectedSection = .portsAudioNet
                    }

                    bentoTile(
                        title: "Firmware Chips",
                        value: "\(state.ecInfo?.components.count ?? 0) Modules",
                        subtitle: state.ecInfo != nil ? "EC \(state.ecInfo!.components.first?.version ?? "")" : "Read-only hardware inventory",
                        icon: "memorychip.fill",
                        tint: .indigo
                    ) {
                        state.selectedSection = .automationsFirmware
                    }
                }
            }
            .padding(22)
        }
        .navigationTitle("Overview")
    }

    private func statusBadge(text: String, color: Color) -> some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.18), in: Capsule())
            .foregroundStyle(color)
    }

    private func flowNode(title: String, value: String, subtitle: String, icon: String, tint: Color) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(tint)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(value)
                    .font(.headline.monospacedDigit())
                Text(subtitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(maxWidth: .infinity)
        .background(.background.opacity(0.55), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func bentoTile(title: String, value: String, subtitle: String, icon: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Image(systemName: icon)
                        .font(.title3)
                        .foregroundStyle(tint)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
                Text(title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(value)
                    .font(.headline)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}
