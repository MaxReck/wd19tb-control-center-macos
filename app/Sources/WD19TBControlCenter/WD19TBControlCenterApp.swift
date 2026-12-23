import AppKit
import SwiftUI
import WD19TBKit

@main
struct WD19TBControlCenterApp: App {
    @State private var state = AppState()

    var body: some Scene {
        Window("WD19TB Control Center", id: "main") {
            MainControlCenterView(state: state)
                .frame(minWidth: 920, minHeight: 620)
        }
        .defaultSize(width: 1080, height: 720)
        .windowResizability(.contentMinSize)

        MenuBarExtra {
            MenuBarPopoverView(state: state)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: menuBarSymbol)
                    .symbolRenderingMode(.hierarchical)
                if !state.menuBarWattsText.isEmpty && state.isDockConnected {
                    Text(state.menuBarWattsText)
                        .font(.system(size: 11, weight: .medium, design: .rounded))
                        .monospacedDigit()
                }
            }
        }
        .menuBarExtraStyle(.window)
    }

    private var menuBarSymbol: String {
        if state.isButtonPressed { return "power.circle.fill" }
        if state.isDockConnected { return "dock.rectangle" }
        return "rectangle.dashed"
    }
}

struct MainControlCenterView: View {
    @Bindable var state: AppState

    var body: some View {
        NavigationSplitView {
            VStack(spacing: 0) {
                // Dock Identity Header inside Sidebar
                HStack(spacing: 10) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(state.isDockConnected ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.15))
                            .frame(width: 36, height: 36)
                        Image(systemName: state.isDockConnected ? "dock.rectangle" : "bolt.slash")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(state.isDockConnected ? Color.accentColor : Color.secondary)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(state.dockName)
                            .font(.headline)
                            .lineLimit(1)
                        HStack(spacing: 5) {
                            Circle()
                                .fill(state.isDockConnected ? Color.green : Color.orange)
                                .frame(width: 7, height: 7)
                            Text(state.isDockConnected ? "Connected • 40 Gb/s" : "Undocked")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.top, 12)
                .padding(.bottom, 10)

                List(ControlSection.allCases, selection: $state.selectedSection) { section in
                    Label(section.rawValue, systemImage: section.sfSymbol)
                        .tag(section)
                }
                .listStyle(.sidebar)

                Divider()

                // Daemon Status Footer
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(state.daemonConnected ? Color.green : Color.red)
                            .frame(width: 7, height: 7)
                        Text(state.daemonConnected ? "Daemon Connected" : "Daemon Offline")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        if state.testMode {
                            Text("TEST")
                                .font(.system(size: 9, weight: .bold))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(Color.orange.opacity(0.22), in: Capsule())
                                .foregroundStyle(.orange)
                        }
                    }
                    HStack(spacing: 8) {
                        Button {
                            state.refreshAll()
                        } label: {
                            Label("Refresh", systemImage: "arrow.clockwise")
                                .font(.caption)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Button {
                            state.safeUndock()
                        } label: {
                            Label("Safe Undock", systemImage: "eject.fill")
                                .font(.caption)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
                .padding(12)
            }
            .navigationSplitViewColumnWidth(min: 215, ideal: 230, max: 260)
        } detail: {
            ZStack(alignment: .bottom) {
                Group {
                    switch state.selectedSection {
                    case .overview:
                        OverviewView(state: state)
                    case .powerButton:
                        PowerButtonStudioView(state: state)
                    case .powerTelemetry:
                        PowerTelemetryView(state: state)
                    case .displays:
                        DisplaysView(state: state)
                    case .portsAudioNet:
                        PortsAudioNetworkView(state: state)
                    case .automationsFirmware:
                        AutomationsFirmwareView(state: state)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                if let banner = state.statusBanner {
                    HStack(spacing: 8) {
                        Image(systemName: state.statusBannerIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                            .foregroundStyle(state.statusBannerIsError ? .red : .green)
                        Text(banner)
                            .font(.callout)
                        Spacer(minLength: 8)
                        Button {
                            state.statusBanner = nil
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(state.statusBannerIsError ? Color.red.opacity(0.4) : Color.green.opacity(0.35), lineWidth: 1)
                    )
                    .shadow(radius: 10, y: 4)
                    .padding(16)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.snappy, value: state.statusBanner)
        }
    }
}
