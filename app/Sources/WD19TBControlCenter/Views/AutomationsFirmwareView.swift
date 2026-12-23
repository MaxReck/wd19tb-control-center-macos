import SwiftUI
import WD19TBKit

struct AutomationsFirmwareView: View {
    @Bindable var state: AppState

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                // On-Dock / On-Undock Automations
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Label("On-Dock & On-Undock Automations", systemImage: "bolt.badge.automatic")
                            .font(.headline)
                        Spacer()
                        Button {
                            state.saveConfig()
                        } label: {
                            Label("Save Rules", systemImage: "checkmark.circle.fill")
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }

                    Toggle("Launch WD19TB Control Center at Login", isOn: Binding(
                        get: { state.launchAtLogin },
                        set: { state.setLaunchAtLogin($0) }
                    ))
                    .toggleStyle(.switch)

                    Toggle("Show Live Wattage in Menu Bar", isOn: $state.config.automations.showWattageInMenuBar)
                        .toggleStyle(.switch)
                        .onChange(of: state.config.automations.showWattageInMenuBar) { _, _ in state.saveConfig() }

                    Toggle("Auto-Enable Keep-Awake (Caffeine) while Docked", isOn: $state.config.automations.autoCaffeineWhenDocked)
                        .toggleStyle(.switch)
                        .onChange(of: state.config.automations.autoCaffeineWhenDocked) { _, _ in state.saveConfig() }

                    Toggle("Auto-Disable Wi-Fi when Dock Ethernet Link is Active", isOn: $state.config.automations.autoDisableWiFiOnDockEthernet)
                        .toggleStyle(.switch)
                        .onChange(of: state.config.automations.autoDisableWiFiOnDockEthernet) { _, _ in state.saveConfig() }

                    Divider()

                    // Auto Audio Routing Profile
                    Toggle("Auto-Switch Audio Devices on Dock / Undock", isOn: $state.config.automations.autoAudioSwitch)
                        .toggleStyle(.switch)
                        .onChange(of: state.config.automations.autoAudioSwitch) { _, _ in state.saveConfig() }

                    if state.config.automations.autoAudioSwitch {
                        let outputs = state.audioDevices.filter { $0.hasOutput }
                        let inputs = state.audioDevices.filter { $0.hasInput }

                        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                            audioPicker("On Dock — Output", selection: $state.config.automations.dockAudioOutputUID, devices: outputs)
                            audioPicker("On Dock — Input", selection: $state.config.automations.dockAudioInputUID, devices: inputs)
                            audioPicker("On Undock — Output", selection: $state.config.automations.undockAudioOutputUID, devices: outputs)
                            audioPicker("On Undock — Input", selection: $state.config.automations.undockAudioInputUID, devices: inputs)
                        }
                    }

                    Divider()

                    // Custom Hooks on Dock / Undock
                    Text("Custom Scripts & Shortcuts (run unprivileged as your user)")
                        .font(.subheadline.weight(.semibold))

                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("On Dock — macOS Shortcut").font(.caption).foregroundStyle(.secondary)
                            TextField("Shortcut name (optional)", text: $state.config.automations.onDockShortcut)
                                .textFieldStyle(.roundedBorder)
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            Text("On Undock — macOS Shortcut").font(.caption).foregroundStyle(.secondary)
                            TextField("Shortcut name (optional)", text: $state.config.automations.onUndockShortcut)
                                .textFieldStyle(.roundedBorder)
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            Text("On Dock — Shell Command").font(.caption).foregroundStyle(.secondary)
                            TextField("zsh command (optional)", text: $state.config.automations.onDockCommand)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(.body, design: .monospaced))
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            Text("On Undock — Shell Command").font(.caption).foregroundStyle(.secondary)
                            TextField("zsh command (optional)", text: $state.config.automations.onUndockCommand)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(.body, design: .monospaced))
                        }
                    }
                }
                .padding(16)
                .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 14, style: .continuous))

                // Firmware & Hardware Inventory (100% Read-Only EC Query)
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Label("Dell WD19TB Firmware & Hardware Inventory (Read-Only)", systemImage: "memorychip.fill")
                            .font(.headline)
                        Spacer()
                        Button {
                            state.checkLVFSUpdates()
                        } label: {
                            if state.isCheckingLVFS {
                                ProgressView().controlSize(.small)
                            } else {
                                Label("Check LVFS for Updates", systemImage: "arrow.down.circle")
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }

                    if let lvfs = state.lvfsResult {
                        HStack(spacing: 10) {
                            Image(systemName: lvfs.errorMessage == nil ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                                .foregroundStyle(lvfs.errorMessage == nil ? .green : .orange)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("LVFS Check (\(lvfs.latestVersion))")
                                    .font(.caption.bold())
                                Text(lvfs.summary)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if let url = URL(string: lvfs.releaseURL) {
                                Link("Open LVFS", destination: url)
                                    .font(.caption)
                            }
                        }
                        .padding(10)
                        .background((lvfs.errorMessage == nil ? Color.green : Color.orange).opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                    }

                    if let ec = state.ecInfo {
                        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                            infoCell("Model", ec.marketingName)
                            infoCell("Service Tag", ec.serviceTag)
                            infoCell("Package FW", ec.packageVersion)
                            infoCell("PSU Brick", "\(ec.powerSupplyWatts)W")
                            infoCell("Module Type", ec.moduleTypeName)
                            infoCell("Board ID", "\(ec.boardId)")
                            infoCell("Port0 Flags", String(format: "0x%04x", ec.port0Status))
                            infoCell("FW State", ec.fwUpdateStatusLabel)
                        }

                        Divider()

                        VStack(spacing: 4) {
                            HStack {
                                Text("Component").font(.caption.bold()).frame(maxWidth: .infinity, alignment: .leading)
                                Text("Location").font(.caption.bold()).frame(width: 110, alignment: .leading)
                                Text("Version").font(.caption.bold()).frame(width: 110, alignment: .trailing)
                            }
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 10)

                            ForEach(ec.components) { comp in
                                HStack {
                                    Text(comp.name)
                                        .font(.callout)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                    Text(comp.location)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .frame(width: 110, alignment: .leading)
                                    Text(comp.version)
                                        .font(.callout.monospaced())
                                        .frame(width: 110, alignment: .trailing)
                                }
                                .padding(.vertical, 5)
                                .padding(.horizontal, 10)
                                .background(.background.opacity(0.45), in: RoundedRectangle(cornerRadius: 8))
                            }
                        }
                    } else {
                        Text("Connect your Dell WD19TB to inspect its 10 internal firmware modules over USB HID-I2C.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(16)
                .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 14, style: .continuous))

                // Daemon Diagnostics
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Label("Daemon & Security Diagnostics", systemImage: "shield.checkered")
                            .font(.headline)
                        Spacer()
                        Button("View Daemon Log") {
                            state.openDaemonLog()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }

                    HStack(spacing: 16) {
                        infoCell("Daemon Status", state.daemonConnected ? "Connected (PID \(state.daemonSnapshot?.pid ?? 0))" : "Offline")
                        infoCell("Uptime", state.daemonSnapshot != nil ? "\(state.daemonSnapshot!.uptimeS)s" : "—")
                        infoCell("Hardware Mode", "100% Read-Only EC & PD")
                        infoCell("Config Path", DockConfig.defaultPath)
                    }
                }
                .padding(16)
                .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .padding(22)
        }
        .navigationTitle("Automations & Firmware")
    }

    private func audioPicker(_ label: String, selection: Binding<String>, devices: [AudioDeviceInfo]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Picker(label, selection: selection) {
                Text("Do Not Change").tag("")
                ForEach(devices) { dev in
                    Text("\(dev.name) (\(dev.transportLabel))").tag(dev.uid)
                }
            }
            .labelsHidden()
            .onChange(of: selection.wrappedValue) { _, _ in state.saveConfig() }
        }
    }

    private func infoCell(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.caption.weight(.medium).monospacedDigit())
                .lineLimit(1)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background.opacity(0.45), in: RoundedRectangle(cornerRadius: 8))
    }
}
