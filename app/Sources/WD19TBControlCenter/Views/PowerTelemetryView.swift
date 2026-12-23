import Charts
import SwiftUI
import WD19TBKit

struct PowerTelemetryView: View {
    @Bindable var state: AppState

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                // Live Host PD & Battery Metrics
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                    metricCard(
                        title: "Dock AC Brick",
                        value: state.ecInfo != nil ? "\(state.ecInfo!.powerSupplyWatts) W" : "—",
                        detail: state.ecInfo?.moduleTypeName ?? "EC Read-Only",
                        icon: "powerplug.fill",
                        tint: .orange
                    )
                    metricCard(
                        title: "Negotiated PD",
                        value: "\(state.hostPower.adapterWatts) W",
                        detail: String(format: "%.1fV @ %.1fA max", state.hostPower.adapterVoltageV, state.hostPower.adapterCurrentA),
                        icon: "bolt.fill",
                        tint: .green
                    )
                    metricCard(
                        title: "Mac Live Draw (SMC)",
                        value: String(format: "%.1f W", state.hostPower.liveSystemPowerW),
                        detail: String(format: "%.2fV • %.2fA%@", state.hostPower.liveVoltageV, state.hostPower.liveCurrentA, state.hostPower.isRealTimeSMC ? " • live" : ""),
                        icon: "waveform.path.ecg",
                        tint: .blue
                    )
                    metricCard(
                        title: "Dock USB Allocated",
                        value: String(format: "%.1f W", state.totalDockUSBAllocatedWatts),
                        detail: "\(state.totalDockUSBDevices) USB dev • \(state.totalDockUSBAllocatedMa) mA",
                        icon: "cable.connector",
                        tint: .teal
                    )
                }

                // PSU Allocation Bar
                if let ec = state.ecInfo, ec.powerSupplyWatts > 0 {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Label("Dock Power Budget (\(ec.powerSupplyWatts)W Dell PSU)", systemImage: "gauge.with.needle")
                                .font(.headline)
                            Spacer()
                            Text("Host PD: \(state.hostPower.adapterWatts)W  •  Reserve for Dock + USB + Rear TBT: \(max(0, ec.powerSupplyWatts - state.hostPower.adapterWatts))W")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        GeometryReader { geo in
                            let total = Double(ec.powerSupplyWatts)
                            let hostFrac = min(1.0, Double(state.hostPower.adapterWatts) / total)
                            let liveFrac = min(hostFrac, state.hostPower.liveSystemPowerW / total)
                            ZStack(alignment: .leading) {
                                RoundedRectangle(cornerRadius: 8)
                                    .fill(Color.secondary.opacity(0.16))
                                RoundedRectangle(cornerRadius: 8)
                                    .fill(Color.blue.opacity(0.28))
                                    .frame(width: geo.size.width * hostFrac)
                                RoundedRectangle(cornerRadius: 8)
                                    .fill(Color.green)
                                    .frame(width: max(6, geo.size.width * liveFrac))
                            }
                        }
                        .frame(height: 16)

                        HStack(spacing: 16) {
                            legendDot(color: .green, label: String(format: "Live Mac Draw (%.1fW)", state.hostPower.liveSystemPowerW))
                            legendDot(color: .blue.opacity(0.5), label: "PD Contract Ceiling (\(state.hostPower.adapterWatts)W)")
                            legendDot(color: .secondary.opacity(0.4), label: String(format: "Dock Reserve (USB %.1fW alloc + Rear TBT + Front USB-C)", state.totalDockUSBAllocatedWatts))
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)

                        HStack(spacing: 8) {
                            Image(systemName: "info.circle")
                                .foregroundStyle(.secondary)
                            Text("Live Mac Draw is read directly from AppleSMC every 1.5s (battery \(state.hostPower.batteryPercent)% • \(state.hostPower.isCharging ? "Charging" : "On AC")). Devices charging directly from the dock's front/rear USB-C ports draw power straight from the \(ec.powerSupplyWatts)W brick—Dell's EC firmware does not expose a wall-side wattmeter for downstream USB-C ports, while USB bus allocations and rear TBT PD contracts update live.")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.top, 2)
                    }
                    .padding(16)
                    .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }

                // Live Power Draw History Chart
                VStack(alignment: .leading, spacing: 10) {
                    Label("Real-Time System Power Draw (Watts)", systemImage: "chart.xyaxis.line")
                        .font(.headline)
                    if state.powerHistory.count > 1 {
                        Chart(state.powerHistory) { sample in
                            AreaMark(
                                x: .value("Time", sample.timestamp),
                                y: .value("Watts", sample.systemPowerWatts)
                            )
                            .foregroundStyle(LinearGradient(colors: [.blue.opacity(0.35), .blue.opacity(0.02)], startPoint: .top, endPoint: .bottom))
                            .interpolationMethod(.catmullRom)

                            LineMark(
                                x: .value("Time", sample.timestamp),
                                y: .value("Watts", sample.systemPowerWatts)
                            )
                            .foregroundStyle(.blue)
                            .lineStyle(StrokeStyle(lineWidth: 2))
                            .interpolationMethod(.catmullRom)
                        }
                        .chartYAxisLabel("Watts")
                        .frame(height: 170)
                    } else {
                        Text("Collecting live power samples…")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .frame(height: 100)
                    }
                }
                .padding(16)
                .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 14, style: .continuous))

                // TI TPS65988 Dual-Port USB-C PD Inspector (from root daemon read-only IECS)
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Label("TI TPS65988 Dual-Port USB-C PD Inspector (Read-Only IECS)", systemImage: "cpu.fill")
                            .font(.headline)
                        Spacer()
                        if let ports = state.daemonSnapshot?.ports {
                            Text("\(ports.count) Port Controller(s)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    if let ports = state.daemonSnapshot?.ports, !ports.isEmpty {
                        ForEach(ports.sorted(by: { $0.addr > $1.addr })) { port in
                            tpsPortCard(port)
                        }
                    } else {
                        Text("Connect the v2 daemon (`sudo install.sh`) to inspect live TI TPS65988 USB-C PD registers (`0x1a`, `0x2f`, `0x32`, `0x34`, `0x58`, `0x75`, `0x77`).")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 8)
                    }
                }
                .padding(16)
                .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .padding(22)
        }
        .navigationTitle("Power & PD Telemetry")
    }

    private func tpsPortCard(_ port: PDPortTelemetry) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(port.portTitle)
                        .font(.subheadline.bold())
                    Text(port.chipFw.isEmpty ? "TI TPS65988 (Route 0x\(String(port.route, radix: 16)), Addr \(port.addr))" : port.chipFw)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text(port.plugPresent ? String(format: "Active: %.1fV @ %.2fA (%.0fW)", port.activePdo.voltageV, port.activePdo.currentA, port.activePdo.watts) : "No Plug")
                    .font(.caption.bold().monospacedDigit())
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background((port.plugPresent ? Color.green : Color.secondary).opacity(0.18), in: Capsule())
                    .foregroundStyle(port.plugPresent ? Color.green : Color.secondary)
            }

            HStack(spacing: 18) {
                Label(port.roleSummary, systemImage: "arrow.left.arrow.right")
                Label(port.orientationLabel, systemImage: "cable.connector")
                if port.dpConfigured {
                    Label("DP Alt-Mode Active", systemImage: "display")
                        .foregroundStyle(.purple)
                }
                Label("Reg 0x75: \(port.reg75)", systemImage: "power.circle")
                    .font(.caption.monospaced())
            }
            .font(.caption)
            .foregroundStyle(.secondary)

            if !port.pdos.isEmpty {
                HStack(spacing: 8) {
                    Text("Source PDOs:")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    ForEach(port.pdos) { pdo in
                        let isActive = pdo.voltageMv == port.activePdo.voltageMv && pdo.currentMa == port.activePdo.currentMa
                        Text(String(format: "%.0fV/%.1fA (%.0fW)", pdo.voltageV, pdo.currentA, pdo.watts))
                            .font(.caption2.monospacedDigit())
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background((isActive ? Color.green : Color.secondary).opacity(isActive ? 0.22 : 0.14), in: RoundedRectangle(cornerRadius: 6))
                            .foregroundStyle(isActive ? Color.green : Color.primary)
                    }
                }
            }
        }
        .padding(14)
        .background(.background.opacity(0.55), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func metricCard(title: String, value: String, detail: String, icon: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: icon)
                    .foregroundStyle(tint)
                Spacer()
            }
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.title2.bold().monospacedDigit())
            Text(detail)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func legendDot(color: Color, label: String) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(label)
        }
    }
}
