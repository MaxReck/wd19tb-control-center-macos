import SwiftUI
import WD19TBKit

struct PowerButtonStudioView: View {
    @Bindable var state: AppState

    private var holdProgress: Double {
        guard state.isButtonPressed, state.config.button.longPressEnabled else { return 0 }
        return min(1.0, Double(state.liveHeldMs) / Double(max(400, state.config.button.longPressMs)))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                // Interactive Physical Dock Button Hero Card
                HStack(spacing: 22) {
                    ZStack {
                        // Outer glow when pressed
                        Circle()
                            .fill(state.isButtonPressed ? Color.accentColor.opacity(0.28) : Color.clear)
                            .frame(width: 112, height: 112)
                            .blur(radius: 10)

                        // Progress arc toward long-press threshold
                        Circle()
                            .stroke(Color.secondary.opacity(0.2), lineWidth: 5)
                            .frame(width: 92, height: 92)

                        Circle()
                            .trim(from: 0, to: holdProgress)
                            .stroke(holdProgress >= 1.0 ? Color.orange : Color.accentColor, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                            .frame(width: 92, height: 92)

                        // Dock top power button cap
                        Circle()
                            .fill(state.isButtonPressed ? Color.accentColor : Color.secondary.opacity(0.22))
                            .frame(width: 74, height: 74)
                            .overlay(
                                Image(systemName: "power")
                                    .font(.system(size: 30, weight: .semibold))
                                    .foregroundStyle(state.isButtonPressed ? Color.white : Color.primary)
                            )
                            .scaleEffect(state.isButtonPressed ? 0.94 : 1.0)
                    }
                    .animation(.easeOut(duration: 0.08), value: state.isButtonPressed)

                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            Text("WD19TB Physical Power Button")
                                .font(.title2.bold())
                            Text(state.isButtonPressed ? "PRESSED" : "IDLE")
                                .font(.caption.bold())
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background((state.isButtonPressed ? Color.green : Color.secondary).opacity(0.18), in: Capsule())
                                .foregroundStyle(state.isButtonPressed ? Color.green : Color.secondary)
                        }

                        HStack(spacing: 16) {
                            Label("Reg 0x75: \(state.lastReg75)", systemImage: "memorychip")
                                .font(.caption.monospaced())
                            Label("Hold: \(state.liveHeldMs) ms", systemImage: "stopwatch")
                                .font(.caption.monospacedDigit())
                        }
                        .foregroundStyle(.secondary)

                        HStack(spacing: 14) {
                            Toggle("Button Enabled", isOn: $state.config.button.enabled)
                                .toggleStyle(.switch)
                                .onChange(of: state.config.button.enabled) { _, _ in state.saveConfig() }

                            Toggle("Live Test Mode (No Sleep/Lock)", isOn: Binding(
                                get: { state.testMode },
                                set: { state.setTestMode($0) }
                            ))
                            .toggleStyle(.switch)
                            .tint(.orange)
                        }
                        .padding(.top, 4)
                    }

                    Spacer()
                }
                .padding(18)
                .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 16, style: .continuous))

                if !state.daemonConnected {
                    HStack(spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text("The v2 root daemon is not connected on `/var/run/wd19tb-powerbutton.sock`. Run `sudo install.sh` to install/upgrade the daemon and enable live button sensing.")
                            .font(.callout)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }

                // Gesture Assignment Cards
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Label("Gesture Actions", systemImage: "hand.tap.fill")
                            .font(.headline)
                        Spacer()
                        Button {
                            state.saveConfig()
                        } label: {
                            Label("Save & Apply", systemImage: "checkmark.circle.fill")
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }

                    // 1. Short Press (Displays Awake)
                    gestureCard(
                        title: "Single Short Press — Displays Awake",
                        subtitle: "Triggered when you tap the dock button while your screens are on",
                        icon: "sun.max.fill",
                        tint: .blue,
                        selection: $state.config.button.shortPressAwake,
                        options: ButtonActionType.awakeOptions,
                        shortcutBinding: $state.config.button.customShortcuts.shortPressAwake,
                        commandBinding: $state.config.button.customCommands.shortPressAwake
                    )

                    // 2. Short Press (Displays Asleep)
                    gestureCard(
                        title: "Single Short Press — Displays Asleep",
                        subtitle: "Triggered when you tap the dock button while screens are off (display sleep)",
                        icon: "moon.stars.fill",
                        tint: .indigo,
                        selection: $state.config.button.shortPressAsleep,
                        options: ButtonActionType.asleepOptions,
                        shortcutBinding: $state.config.button.customShortcuts.shortPressAsleep,
                        commandBinding: $state.config.button.customCommands.shortPressAsleep
                    )

                    // 3. Double Press
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Image(systemName: "hand.tap.fill")
                                .foregroundStyle(.teal)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Double Press")
                                    .font(.subheadline.weight(.semibold))
                                Text("Enabling double-press waits \(state.config.button.doublePressWindowMs) ms after first release before firing single-press")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Toggle("", isOn: $state.config.button.doublePressEnabled)
                                .labelsHidden()
                                .toggleStyle(.switch)
                                .onChange(of: state.config.button.doublePressEnabled) { _, _ in state.saveConfig() }
                        }

                        if state.config.button.doublePressEnabled {
                            actionPickerRow(
                                selection: $state.config.button.doublePressAction,
                                options: ButtonActionType.doublePressOptions,
                                shortcutBinding: $state.config.button.customShortcuts.doublePress,
                                commandBinding: $state.config.button.customCommands.doublePress
                            )
                        }
                    }
                    .padding(14)
                    .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 14, style: .continuous))

                    // 4. Long Press
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Image(systemName: "timer")
                                .foregroundStyle(.orange)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Long Press (Hold ≥ \(state.config.button.longPressMs) ms)")
                                    .font(.subheadline.weight(.semibold))
                                Text("Fires automatically once held past the threshold; suppresses short press on release")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Toggle("", isOn: $state.config.button.longPressEnabled)
                                .labelsHidden()
                                .toggleStyle(.switch)
                                .onChange(of: state.config.button.longPressEnabled) { _, _ in state.saveConfig() }
                        }

                        if state.config.button.longPressEnabled {
                            actionPickerRow(
                                selection: $state.config.button.longPressAction,
                                options: ButtonActionType.longPressOptions,
                                shortcutBinding: $state.config.button.customShortcuts.longPress,
                                commandBinding: $state.config.button.customCommands.longPress
                            )
                        }
                    }
                    .padding(14)
                    .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }

                // Timing & Sensitivity Sliders
                VStack(alignment: .leading, spacing: 12) {
                    Label("Timing & Debounce", systemImage: "slider.horizontal.3")
                        .font(.headline)

                    timingRow(
                        title: "Long-Press Hold Threshold",
                        value: $state.config.button.longPressMs,
                        range: 500...3000,
                        step: 100
                    )
                    timingRow(
                        title: "Double-Press Detection Window",
                        value: $state.config.button.doublePressWindowMs,
                        range: 200...800,
                        step: 20
                    )
                    timingRow(
                        title: "Post-Action Cooldown",
                        value: $state.config.button.cooldownMs,
                        range: 200...2000,
                        step: 50
                    )
                }
                .padding(16)
                .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 14, style: .continuous))

                // Live Event Timeline
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Label("Live Button & Daemon Events", systemImage: "list.bullet.rectangle")
                            .font(.headline)
                        Spacer()
                        Button("Open Full Log") {
                            state.openDaemonLog()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }

                    if state.events.isEmpty {
                        Text("Press the WD19TB power button (or enable Live Test Mode) to watch events stream in real time.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 8)
                    } else {
                        VStack(spacing: 6) {
                            ForEach(state.events.prefix(20)) { ev in
                                HStack(spacing: 10) {
                                    Text(ev.date, format: .dateTime.hour().minute().second())
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                        .frame(width: 68, alignment: .leading)
                                    Text(ev.kind.uppercased())
                                        .font(.system(size: 10, weight: .bold))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(eventColor(ev.kind).opacity(0.18), in: Capsule())
                                        .foregroundStyle(eventColor(ev.kind))
                                        .frame(width: 96, alignment: .center)
                                    Text(ev.detail)
                                        .font(.callout)
                                        .lineLimit(1)
                                    Spacer()
                                    if ev.heldMs > 0 {
                                        Text("\(ev.heldMs) ms")
                                            .font(.caption.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .padding(.vertical, 4)
                                .padding(.horizontal, 8)
                                .background(.background.opacity(0.45), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            }
                        }
                    }
                }
                .padding(16)
                .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .padding(22)
        }
        .navigationTitle("Power Button Studio")
    }

    private func gestureCard(
        title: String,
        subtitle: String,
        icon: String,
        tint: Color,
        selection: Binding<ButtonActionType>,
        options: [ButtonActionType],
        shortcutBinding: Binding<String>,
        commandBinding: Binding<String>
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .foregroundStyle(tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            actionPickerRow(
                selection: selection,
                options: options,
                shortcutBinding: shortcutBinding,
                commandBinding: commandBinding
            )
        }
        .padding(14)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    @ViewBuilder
    private func actionPickerRow(
        selection: Binding<ButtonActionType>,
        options: [ButtonActionType],
        shortcutBinding: Binding<String>,
        commandBinding: Binding<String>
    ) -> some View {
        HStack {
            Picker("Action", selection: selection) {
                ForEach(options) { opt in
                    Label(opt.displayName, systemImage: opt.sfSymbol).tag(opt)
                }
            }
            .pickerStyle(.menu)
            .onChange(of: selection.wrappedValue) { _, _ in state.saveConfig() }

            if selection.wrappedValue != .none && selection.wrappedValue != .shortcut && selection.wrappedValue != .shellCommand {
                Button("Test") {
                    state.triggerDaemonAction(selection.wrappedValue)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }

        if selection.wrappedValue == .shortcut {
            HStack {
                TextField("Exact macOS Shortcut name (e.g., Desk Mode)", text: shortcutBinding)
                    .textFieldStyle(.roundedBorder)
                Button("Run") {
                    state.testCustomShortcut(shortcutBinding.wrappedValue)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        } else if selection.wrappedValue == .shellCommand {
            HStack {
                TextField("zsh command (runs as your user, never root)", text: commandBinding)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.body, design: .monospaced))
                Button("Run") {
                    state.testCustomShell(commandBinding.wrappedValue)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
    }

    private func timingRow(title: String, value: Binding<Int>, range: ClosedRange<Int>, step: Int) -> some View {
        HStack {
            Text(title)
                .font(.callout)
                .frame(width: 220, alignment: .leading)
            Slider(
                value: Binding(
                    get: { Double(value.wrappedValue) },
                    set: { value.wrappedValue = Int(($0 / Double(step)).rounded()) * step }
                ),
                in: Double(range.lowerBound)...Double(range.upperBound)
            )
            Text("\(value.wrappedValue) ms")
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 68, alignment: .trailing)
        }
    }

    private func eventColor(_ kind: String) -> Color {
        switch kind {
        case "button_down": return .green
        case "button_up": return .blue
        case "gesture": return .purple
        case "dock": return .teal
        case "automation": return .orange
        default: return .secondary
        }
    }
}
