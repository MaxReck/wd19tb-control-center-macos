import AppKit
import SwiftUI
import WD19TBKit

struct MenuBarPopoverView: View {
    @Bindable var state: AppState
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Header
            HStack(spacing: 10) {
                Image(systemName: state.isDockConnected ? "dock.rectangle" : "bolt.slash")
                    .font(.title2)
                    .foregroundStyle(state.isDockConnected ? Color.accentColor : Color.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(state.dockName)
                        .font(.headline)
                    HStack(spacing: 6) {
                        Circle()
                            .fill(state.isDockConnected ? .green : .orange)
                            .frame(width: 7, height: 7)
                        if let ec = state.ecInfo {
                            Text("\(ec.powerSupplyWatts)W PSU → \(state.hostPower.adapterWatts)W PD • \(String(format: "%.1fW", state.hostPower.liveSystemPowerW))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        } else {
                            Text(state.isDockConnected ? "Connected" : "Dock Not Detected")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                Spacer()
                if state.isButtonPressed {
                    Image(systemName: "power.circle.fill")
                        .foregroundStyle(.green)
                        .font(.title3)
                }
            }

            // Quick Power Action Bar
            HStack(spacing: 8) {
                quickTile(title: "Sleep\nDisplays", icon: "display.trianglebadge.exclamationmark", active: false) {
                    state.triggerDaemonAction(.lockAndDisplaySleep)
                }
                quickTile(title: "Wake\nDisplays", icon: "sun.max.fill", active: false) {
                    state.triggerDaemonAction(.wakeDisplays)
                }
                quickTile(title: "Keep\nAwake", icon: "cup.and.saucer.fill", active: state.caffeineActive) {
                    state.setCaffeine(!state.caffeineActive)
                }
                quickTile(title: "Safe\nUndock", icon: "eject.fill", active: !state.dockVolumes.isEmpty) {
                    state.safeUndock()
                }
            }

            // External Display Brightness Sliders (DDC/CI)
            let externalDisplays = state.displays.filter { !$0.isBuiltIn && $0.ddcAvailable }
            if !externalDisplays.isEmpty {
                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    Text("EXTERNAL DISPLAYS (DDC/CI)")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)

                    ForEach(externalDisplays) { disp in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Image(systemName: "display")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Text(disp.name)
                                    .font(.caption.weight(.medium))
                                    .lineLimit(1)
                                Spacer()
                                Text("\(disp.brightness)%")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }
                            Slider(
                                value: Binding(
                                    get: { Double(disp.brightness) },
                                    set: { state.setDisplayBrightness(displayID: disp.id, value: Int($0.rounded())) }
                                ),
                                in: 0...Double(max(100, disp.maxBrightness))
                            )
                            .controlSize(.small)
                        }
                    }
                }
            }

            // Quick Audio Switcher
            let outputs = state.audioDevices.filter { $0.hasOutput }
            if !outputs.isEmpty {
                Divider()
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("AUDIO OUTPUT")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        if let curOut = outputs.first(where: { $0.isDefaultOutput }) {
                            Button {
                                state.toggleAudioMute(device: curOut, isInput: false)
                            } label: {
                                Label(curOut.isMuted ? "Unmute" : "Mute", systemImage: curOut.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                                    .font(.caption2)
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                    ForEach(outputs.prefix(4)) { dev in
                        Button {
                            state.setDefaultAudio(device: dev, isInput: false)
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: dev.isDefaultOutput ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(dev.isDefaultOutput ? Color.accentColor : Color.secondary)
                                    .font(.caption)
                                Text(dev.name)
                                    .font(.caption)
                                    .lineLimit(1)
                                Spacer()
                                Text(dev.transportLabel)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            if let banner = state.statusBanner {
                Text(banner)
                    .font(.caption2)
                    .foregroundStyle(state.statusBannerIsError ? .red : .green)
                    .lineLimit(2)
            }

            Divider()

            HStack {
                Button {
                    openWindow(id: "main")
                    NSApp.activate(ignoringOtherApps: true)
                } label: {
                    Label("Open Control Center…", systemImage: "macwindow")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                Spacer()

                Button("Quit") {
                    NSApp.terminate(nil)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(14)
        .frame(width: 340)
    }

    private func quickTile(title: String, icon: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(active ? Color.white : Color.accentColor)
                Text(title)
                    .font(.system(size: 10, weight: .medium))
                    .multilineTextAlignment(.center)
                    .foregroundStyle(active ? Color.white : Color.primary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(active ? Color.accentColor : Color.secondary.opacity(0.12))
            )
        }
        .buttonStyle(.plain)
    }
}
