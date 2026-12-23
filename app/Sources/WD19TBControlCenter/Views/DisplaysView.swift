import SwiftUI
import WD19TBKit

struct DisplaysView: View {
    @Bindable var state: AppState

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                // Global Display Bar
                HStack(spacing: 12) {
                    Label("\(state.displays.count) Online Display(s)", systemImage: "display.2")
                        .font(.headline)
                    Spacer()

                    Button {
                        state.refreshDisplays(probeDDC: true)
                    } label: {
                        if state.isScanningDisplays {
                            ProgressView().controlSize(.small)
                        } else {
                            Label("Re-scan DDC/CI", systemImage: "arrow.clockwise")
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button {
                        state.triggerDaemonAction(.lockAndDisplaySleep)
                    } label: {
                        Label("Lock + Sleep Displays", systemImage: "lock.display")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)

                    Button {
                        state.triggerDaemonAction(.wakeDisplays)
                    } label: {
                        Label("Wake Displays", systemImage: "sun.max.fill")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .padding(16)
                .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 14, style: .continuous))

                ForEach(state.displays) { disp in
                    displayCard(disp)
                }
            }
            .padding(22)
        }
        .navigationTitle("Displays & DDC/CI")
    }

    private func displayCard(_ disp: ExternalDisplayInfo) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: disp.isBuiltIn ? "laptopcomputer" : "display")
                    .font(.title2)
                    .foregroundStyle(disp.isBuiltIn ? Color.secondary : Color.accentColor)
                    .frame(width: 34)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(disp.name)
                            .font(.headline)
                        Text(disp.isBuiltIn ? "Built-in" : "External (Dock / DP)")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background((disp.isBuiltIn ? Color.secondary : Color.purple).opacity(0.18), in: Capsule())
                            .foregroundStyle(disp.isBuiltIn ? Color.secondary : Color.purple)

                        if !disp.isBuiltIn {
                            Text(disp.ddcResponsive ? "DDC/CI Live" : (disp.ddcAvailable ? "DDC/CI Standby" : "No DDC Proxy"))
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background((disp.ddcResponsive ? Color.green : Color.orange).opacity(0.18), in: Capsule())
                                .foregroundStyle(disp.ddcResponsive ? .green : .orange)
                        }
                    }

                    Text("\(disp.resolutionLabel)  •  Display ID 0x\(String(disp.id, radix: 16))\(disp.avServiceLocation.isEmpty ? "" : " • \(disp.avServiceLocation)")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                if !disp.isBuiltIn && disp.ddcAvailable {
                    Button {
                        state.standbyMonitor(displayID: disp.id)
                    } label: {
                        Label("Standby", systemImage: "moon.fill")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }

            if !disp.isBuiltIn {
                if disp.ddcAvailable {
                    if !disp.ddcResponsive {
                        HStack(spacing: 8) {
                            Image(systemName: "info.circle.fill")
                                .foregroundStyle(.orange)
                            Text("Monitor didn't reply to DDC/CI read. If sliders don't change brightness, enable **DDC/CI** inside the monitor's physical OSD settings menu and click **Re-scan DDC/CI**.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(10)
                        .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                    }

                    // Brightness Slider
                    HStack(spacing: 12) {
                        Label("Brightness", systemImage: "sun.max.fill")
                            .font(.callout)
                            .frame(width: 110, alignment: .leading)
                        Slider(
                            value: Binding(
                                get: { Double(disp.brightness) },
                                set: { state.setDisplayBrightness(displayID: disp.id, value: Int($0.rounded())) }
                            ),
                            in: 0...Double(max(100, disp.maxBrightness))
                        )
                        Text("\(disp.brightness)%")
                            .font(.callout.monospacedDigit())
                            .frame(width: 44, alignment: .trailing)
                    }

                    // Contrast Slider
                    HStack(spacing: 12) {
                        Label("Contrast", systemImage: "circle.lefthalf.filled")
                            .font(.callout)
                            .frame(width: 110, alignment: .leading)
                        Slider(
                            value: Binding(
                                get: { Double(disp.contrast) },
                                set: { state.setDisplayContrast(displayID: disp.id, value: Int($0.rounded())) }
                            ),
                            in: 0...Double(max(100, disp.maxContrast))
                        )
                        Text("\(disp.contrast)%")
                            .font(.callout.monospacedDigit())
                            .frame(width: 44, alignment: .trailing)
                    }

                    // Input Source Switcher
                    HStack(spacing: 8) {
                        Label("Input Source", systemImage: "rectangle.connected.to.line.below")
                            .font(.callout)
                            .frame(width: 110, alignment: .leading)
                        ForEach(MonitorInputSource.allCases) { src in
                            let isCurrent = disp.inputSource == src.rawValue
                            Button(src.label) {
                                state.setDisplayInput(displayID: disp.id, input: src)
                            }
                            .buttonStyle(.bordered)
                            .tint(isCurrent ? .accentColor : .secondary)
                            .controlSize(.small)
                        }
                    }
                }
            } else {
                Text("Built-in Liquid Retina XDR brightness is managed natively by macOS Display / keyboard keys.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}
