import SwiftUI
import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
    }
}

@main
struct MacMirrorApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var appState = AppState()
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        Window("MacMirror", id: "main") {
            DashboardView()
                .environmentObject(appState)
                .frame(width: 780, height: 560)
        }
        .windowResizability(.contentSize)

        MenuBarExtra {
            MenuBarContentView(openDashboard: {
                NSApp.activate(ignoringOtherApps: true)
                openWindow(id: "main")
            })
            .environmentObject(appState)
        } label: {
            Image(systemName: appState.isRunning ? "macbook.and.ipad" : "display")
                .symbolRenderingMode(.hierarchical)
        }
        .menuBarExtraStyle(.window)
    }
}

struct DashboardView: View {
    @EnvironmentObject var appState: AppState

    var body: some View {
        HStack(spacing: 20) {
            // Left: Connection, QR & PIN Card
            VStack(spacing: 16) {
                HStack(spacing: 10) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(LinearGradient(colors: [.blue, .purple], startPoint: .topLeading, endPoint: .bottomTrailing))
                            .frame(width: 42, height: 42)
                        Image(systemName: "macbook.and.ipad")
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(.white)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text("MacMirror")
                            .font(.title2.bold())
                        Text("Touch-control your Mac from your tablet")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }

                // Status & Start/Stop button
                HStack {
                    HStack(spacing: 8) {
                        Circle()
                            .fill(statusColor)
                            .frame(width: 10, height: 10)
                        Text(statusLabel)
                            .font(.subheadline.weight(.medium))
                    }
                    Spacer()
                    Button(action: { appState.toggleMirroring() }) {
                        Label(appState.isRunning ? "Stop Mirroring" : "Start Mirroring",
                              systemImage: appState.isRunning ? "stop.fill" : "play.fill")
                            .frame(minWidth: 135)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(appState.isRunning ? .red : .blue)
                    .controlSize(.large)
                }
                .padding(12)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                // QR Code Panel
                VStack(spacing: 10) {
                    if let qr = appState.makeQRCodeImage(for: appState.mirrorURLString) {
                        Image(nsImage: qr)
                            .interpolation(.none)
                            .resizable()
                            .scaledToFit()
                            .frame(width: 184, height: 184)
                            .padding(10)
                            .background(.white, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .opacity(appState.isRunning ? 1.0 : 0.45)
                            .overlay {
                                if !appState.isRunning {
                                    Text("Press Start\nto Mirror")
                                        .font(.caption.bold())
                                        .multilineTextAlignment(.center)
                                        .padding(8)
                                        .background(.ultraThickMaterial, in: RoundedRectangle(cornerRadius: 8))
                                }
                            }
                    }

                    Text("Scan with your Android Tablet camera or open in Chrome:")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    HStack(spacing: 6) {
                        Text(appState.mirrorURLString)
                            .font(.system(.callout, design: .monospaced).weight(.semibold))
                            .textSelection(.enabled)
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(appState.mirrorURLString, forType: .string)
                            appState.copiedURL = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { appState.copiedURL = false }
                        } label: {
                            Image(systemName: appState.copiedURL ? "checkmark" : "doc.on.doc")
                        }
                        .buttonStyle(.borderless)
                        .help("Copy URL")

                        Button {
                            appState.refreshNetworkInterfaces()
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .buttonStyle(.borderless)
                        .help("Refresh Wi-Fi IP")
                    }

                    if appState.localIPs.count > 1 {
                        Picker("Network IP", selection: $appState.selectedIP) {
                            ForEach(appState.localIPs, id: \.self) { ip in
                                Text(ip).tag(ip)
                            }
                        }
                        .labelsHidden()
                        .frame(maxWidth: 180)
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity)
                .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 14, style: .continuous))

                // PIN Bar
                HStack {
                    Toggle("Require Pairing PIN", isOn: $appState.requirePin)
                        .onChange(of: appState.requirePin) { _, _ in
                            appState.syncServerConfig()
                        }
                    Spacer()
                    if appState.requirePin {
                        Text(appState.pinCode)
                            .font(.system(.title3, design: .monospaced).bold())
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(.blue.opacity(0.15), in: RoundedRectangle(cornerRadius: 8))
                        Button {
                            appState.regeneratePIN()
                        } label: {
                            Image(systemName: "arrow.triangle.2.circlepath")
                        }
                        .buttonStyle(.borderless)
                        .help("New PIN")
                    }
                }
                .padding(12)
                .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .frame(width: 330)

            // Right: Permissions, Stream Settings & Connected Tablets
            VStack(alignment: .leading, spacing: 14) {
                if let err = appState.errorMessage {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text(err)
                            .font(.caption)
                            .lineLimit(3)
                        Spacer()
                        Button("Dismiss") { appState.errorMessage = nil }
                            .font(.caption)
                    }
                    .padding(10)
                    .background(.orange.opacity(0.15), in: RoundedRectangle(cornerRadius: 10))
                }

                // Permissions Card
                GroupBox("macOS Permissions") {
                    VStack(spacing: 10) {
                        PermissionRow(
                            title: "Screen Recording",
                            subtitle: "Required to stream your Mac display",
                            granted: appState.hasScreenPermission,
                            onGrant: {
                                appState.requestScreenPermission()
                                appState.openSystemSettingsPrivacy("Privacy_ScreenCapture")
                            }
                        )
                        Divider()
                        PermissionRow(
                            title: "Accessibility Control",
                            subtitle: "Required so tablet touches click & type",
                            granted: appState.hasAccessibilityPermission,
                            onGrant: {
                                appState.requestAccessibilityPermission()
                                appState.openSystemSettingsPrivacy("Privacy_Accessibility")
                            }
                        )
                        if !appState.hasScreenPermission || !appState.hasAccessibilityPermission {
                            Divider()
                            HStack {
                                Text("If MacMirror isn't listed in System Settings, click '+' and select it.")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Button("Show App in Finder") {
                                    appState.revealAppInFinder()
                                }
                                .controlSize(.small)
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }

                // Display & Quality
                GroupBox("Stream Settings") {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("Display")
                                .frame(width: 70, alignment: .leading)
                            Picker("", selection: $appState.selectedDisplayID) {
                                ForEach(appState.displays) { d in
                                    Text(d.name).tag(d.id)
                                }
                            }
                            .labelsHidden()
                            .onChange(of: appState.selectedDisplayID) { _, _ in
                                appState.restartCaptureIfRunning()
                            }
                        }

                        HStack {
                            Text("Quality")
                                .frame(width: 70, alignment: .leading)
                            Picker("", selection: $appState.quality) {
                                ForEach(StreamQuality.allCases) { q in
                                    Text(q.rawValue).tag(q)
                                }
                            }
                            .labelsHidden()
                            .onChange(of: appState.quality) { _, _ in
                                appState.restartCaptureIfRunning()
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }

                // Connected Tablets
                GroupBox {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("Connected Tablets (\(appState.connectedClients.count))")
                                .font(.headline)
                            Spacer()
                            if !appState.connectedClients.isEmpty {
                                Button("Disconnect All") {
                                    appState.disconnectAllClients()
                                }
                                .font(.caption)
                            }
                        }

                        if appState.connectedClients.isEmpty {
                            Text("No tablet connected yet. Ensure your Mac and tablet are on the same Wi-Fi, then scan the QR code.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .padding(.vertical, 6)
                        } else {
                            ForEach(appState.connectedClients) { client in
                                HStack {
                                    Image(systemName: "ipad.landscape")
                                        .foregroundStyle(.green)
                                    VStack(alignment: .leading) {
                                        Text(client.deviceName)
                                            .font(.subheadline.weight(.medium))
                                        Text(client.remoteAddress)
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Text("Active")
                                        .font(.caption2.bold())
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 3)
                                        .background(.green.opacity(0.18), in: Capsule())
                                        .foregroundStyle(.green)
                                }
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }

                // Tablet Gesture Guide
                GroupBox("Tablet Touch Gestures") {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("• **Tap**: Click  ·  **Double-Tap**: Double-click  ·  **Hold & Drag**: Drag / Select")
                        Text("• **Long-Press** or **Two-Finger Tap**: Right-click")
                        Text("• **Two-Finger Drag**: Smooth Scroll  ·  **Floating Pill**: Trackpad Mode, Keyboard & Shortcuts")
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 2)
                }

                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity)
        }
        .padding(20)
    }

    private var statusColor: Color {
        if !appState.isRunning { return .gray }
        return appState.connectedClients.isEmpty ? .orange : .green
    }

    private var statusLabel: String {
        if !appState.isRunning { return "Mirroring Off" }
        if appState.connectedClients.isEmpty { return "Waiting for Tablet..." }
        return "Mirroring Active"
    }
}

struct PermissionRow: View {
    let title: String
    let subtitle: String
    let granted: Bool
    let onGrant: () -> Void

    var body: some View {
        HStack {
            Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .foregroundStyle(granted ? .green : .orange)
                .font(.title3)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.subheadline.weight(.medium))
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if granted {
                Text("Granted")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.green)
            } else {
                Button("Grant Access", action: onGrant)
                    .controlSize(.small)
            }
        }
    }
}

struct MenuBarContentView: View {
    @EnvironmentObject var appState: AppState
    let openDashboard: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: "macbook.and.ipad")
                    .foregroundStyle(.blue)
                Text("MacMirror")
                    .font(.headline)
                Spacer()
                Text(appState.isRunning ? "ON" : "OFF")
                    .font(.caption.bold())
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(appState.isRunning ? Color.green.opacity(0.2) : Color.gray.opacity(0.2), in: Capsule())
                    .foregroundStyle(appState.isRunning ? .green : .secondary)
            }

            if appState.isRunning {
                VStack(alignment: .leading, spacing: 4) {
                    Text(appState.mirrorURLString)
                        .font(.system(.caption, design: .monospaced))
                    if appState.requirePin {
                        Text("PIN: \(appState.pinCode)")
                            .font(.system(.caption, design: .monospaced).bold())
                    }
                    Text("\(appState.connectedClients.count) tablet(s) connected")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
            }

            Button(action: { appState.toggleMirroring() }) {
                Label(appState.isRunning ? "Stop Mirroring" : "Start Mirroring",
                      systemImage: appState.isRunning ? "stop.fill" : "play.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(appState.isRunning ? .red : .blue)

            Divider()

            Button("Open MacMirror Window...") {
                openDashboard()
            }

            if !appState.connectedClients.isEmpty {
                Button("Disconnect Tablets") {
                    appState.disconnectAllClients()
                }
            }

            Divider()

            Button("Quit MacMirror") {
                NSApplication.shared.terminate(nil)
            }
        }
        .padding(12)
        .frame(width: 260)
    }
}
