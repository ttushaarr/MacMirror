import Foundation
import SwiftUI
import AppKit
import CoreGraphics
import CoreImage.CIFilterBuiltins
import ApplicationServices
import Combine

@MainActor
final class AppState: ObservableObject {
    @Published var isRunning = false
    @Published var port: UInt16 = 8420
    @Published var pinCode: String = AppState.generatePIN()
    @Published var requirePin: Bool = true
    @Published var quality: StreamQuality = .balanced
    @Published var displays: [DisplayInfo] = []
    @Published var selectedDisplayID: CGDirectDisplayID = CGMainDisplayID()
    @Published var connectedClients: [ConnectedClientInfo] = []
    @Published var localIPs: [String] = []
    @Published var selectedIP: String = ""
    @Published var statusMessage: String = "Ready to mirror"
    @Published var errorMessage: String?
    @Published var copiedURL = false

    @Published var hasScreenPermission: Bool = false
    @Published var hasAccessibilityPermission: Bool = false

    let captureEngine = ScreenCaptureEngine()
    let inputInjector = InputInjector()
    let server = WebSocketHTTPServer()

    private var permissionTimer: Timer?
    private var activityToken: NSObjectProtocol?
    private let qrContext = CIContext()

    init() {
        refreshNetworkInterfaces()
        refreshPermissions()
        setupCallbacks()

        Task {
            await refreshDisplays()
        }

        // Periodically check permissions so UI updates immediately once user toggles them in System Settings
        permissionTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refreshPermissions()
            }
        }
    }

    var mirrorURLString: String {
        let host = selectedIP.isEmpty ? "127.0.0.1" : selectedIP
        return "http://\(host):\(port)"
    }

    static func generatePIN() -> String {
        String(format: "%04d", Int.random(in: 1000...9999))
    }

    func regeneratePIN() {
        pinCode = Self.generatePIN()
        syncServerConfig()
    }

    func refreshPermissions() {
        hasScreenPermission = CGPreflightScreenCaptureAccess()
        hasAccessibilityPermission = AXIsProcessTrusted()
    }

    func requestScreenPermission() {
        CGRequestScreenCaptureAccess()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            self?.refreshPermissions()
        }
    }

    func requestAccessibilityPermission() {
        let key = "AXTrustedCheckOptionPrompt" as CFString
        let options = [key: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            self?.refreshPermissions()
        }
    }

    func revealAppInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
    }

    func openSystemSettingsPrivacy(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
            NSWorkspace.shared.open(url)
        }
    }

    func refreshDisplays() async {
        do {
            let list = try await ScreenCaptureEngine.availableDisplays()
            self.displays = list
            if !list.contains(where: { $0.id == selectedDisplayID }), let first = list.first {
                selectedDisplayID = first.id
            }
            if !list.isEmpty {
                hasScreenPermission = true
            }
        } catch {
            // If permission hasn't been granted yet, ScreenCaptureKit throws; keep main display fallback
            self.displays = [
                DisplayInfo(
                    id: CGMainDisplayID(),
                    name: "Main Display",
                    width: CGDisplayPixelsWide(CGMainDisplayID()),
                    height: CGDisplayPixelsHigh(CGMainDisplayID())
                )
            ]
        }
    }

    func refreshNetworkInterfaces() {
        let found = Self.discoverLocalIPv4Addresses()
        self.localIPs = found
        if !found.contains(selectedIP) {
            self.selectedIP = found.first ?? ""
        }
    }

    func startMirroring() {
        errorMessage = nil
        refreshPermissions()
        refreshNetworkInterfaces()

        if !hasScreenPermission {
            requestScreenPermission()
            openSystemSettingsPrivacy("Privacy_ScreenCapture")
            errorMessage = "Enable Screen Recording for MacMirror in System Settings → Privacy & Security → Screen Recording (use '+' if not listed), then click Start Mirroring again."
            statusMessage = "Waiting for Screen Recording permission"
            return
        }
        if !hasAccessibilityPermission {
            requestAccessibilityPermission()
        }

        Task {
            do {
                inputInjector.updateDisplay(displayID: selectedDisplayID)
                try await captureEngine.start(displayID: selectedDisplayID, quality: quality)
                let dims = captureEngine.currentDimensions()
                server.updateConfig(pinCode: pinCode, requirePin: requirePin, width: dims.width, height: dims.height)
                try server.start(port: port)
                beginMirrorActivity()
                isRunning = true
                statusMessage = "Listening on \(mirrorURLString)"
                await refreshDisplays()
            } catch {
                endMirrorActivity()
                await captureEngine.stop()
                server.stop()
                isRunning = false
                errorMessage = "Could not start mirroring: \(error.localizedDescription)"
                statusMessage = "Stopped"
            }
        }
    }

    func stopMirroring() {
        Task {
            endMirrorActivity()
            await captureEngine.stop()
            server.stop()
            isRunning = false
            connectedClients = []
            statusMessage = "Stopped"
        }
    }

    private func beginMirrorActivity() {
        endMirrorActivity()
        activityToken = ProcessInfo.processInfo.beginActivity(
            options: [.userInteractive, .idleDisplaySleepDisabled, .idleSystemSleepDisabled],
            reason: "MacMirror active screen mirroring"
        )
    }

    private func endMirrorActivity() {
        if let token = activityToken {
            ProcessInfo.processInfo.endActivity(token)
            activityToken = nil
        }
    }

    func toggleMirroring() {
        if isRunning {
            stopMirroring()
        } else {
            startMirroring()
        }
    }

    func restartCaptureIfRunning() {
        guard isRunning else { return }
        Task {
            do {
                inputInjector.updateDisplay(displayID: selectedDisplayID)
                try await captureEngine.start(displayID: selectedDisplayID, quality: quality)
                let dims = captureEngine.currentDimensions()
                server.updateConfig(pinCode: pinCode, requirePin: requirePin, width: dims.width, height: dims.height)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    func syncServerConfig() {
        let dims = captureEngine.currentDimensions()
        server.updateConfig(pinCode: pinCode, requirePin: requirePin, width: dims.width, height: dims.height)
    }

    func disconnectAllClients() {
        server.disconnectAllClients()
    }

    func makeQRCodeImage(for string: String) -> NSImage? {
        guard let data = string.data(using: .utf8) else { return nil }
        let filter = CIFilter.qrCodeGenerator()
        filter.setValue(data, forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 10, y: 10))
        guard let cgImg = qrContext.createCGImage(scaled, from: scaled.extent) else { return nil }
        return NSImage(cgImage: cgImg, size: NSSize(width: 220, height: 220))
    }

    // MARK: - Private Setup

    private func setupCallbacks() {
        let srv = server
        captureEngine.onFrame = { data in
            srv.broadcastFrame(data)
        }

        captureEngine.onError = { [weak self] msg in
            Task { @MainActor in
                guard let self, self.isRunning else { return }
                // Attempt automatic capture recovery on display mode / transient SCStream interruption
                try? await Task.sleep(for: .seconds(1))
                guard self.isRunning else { return }
                do {
                    try await self.captureEngine.start(displayID: self.selectedDisplayID, quality: self.quality)
                } catch {
                    self.endMirrorActivity()
                    self.errorMessage = "Capture stopped: \(msg)"
                    self.isRunning = false
                    self.server.stop()
                }
            }
        }

        server.onClientsChanged = { [weak self] clients in
            Task { @MainActor in
                self?.connectedClients = clients
            }
        }

        server.onServerError = { [weak self] msg in
            Task { @MainActor in
                self?.errorMessage = "Server error: \(msg)"
                self?.isRunning = false
                await self?.captureEngine.stop()
            }
        }

        let injector = inputInjector
        server.onControlMessage = { json in
            guard let type = json["type"] as? String else { return }
            switch type {
            case "move":
                if let x = json["x"] as? Double, let y = json["y"] as? Double {
                    let dragging = (json["dragging"] as? Bool) ?? false
                    injector.moveNormalized(x: x, y: y, dragging: dragging)
                }
            case "down":
                if let x = json["x"] as? Double, let y = json["y"] as? Double {
                    let button = (json["button"] as? String) ?? "left"
                    let count = (json["clicks"] as? Int) ?? 1
                    injector.mouseDownNormalized(x: x, y: y, button: button, clickCount: count)
                }
            case "up":
                if let x = json["x"] as? Double, let y = json["y"] as? Double {
                    let button = (json["button"] as? String) ?? "left"
                    let count = (json["clicks"] as? Int) ?? 1
                    injector.mouseUpNormalized(x: x, y: y, button: button, clickCount: count)
                }
            case "click":
                if let x = json["x"] as? Double, let y = json["y"] as? Double {
                    let button = (json["button"] as? String) ?? "left"
                    let count = (json["clicks"] as? Int) ?? 1
                    injector.clickNormalized(x: x, y: y, button: button, clickCount: count)
                }
            case "rel_move":
                if let dx = json["dx"] as? Double, let dy = json["dy"] as? Double {
                    let dragging = (json["dragging"] as? Bool) ?? false
                    injector.moveRelative(dx: dx, dy: dy, dragging: dragging)
                }
            case "cur_click":
                let button = (json["button"] as? String) ?? "left"
                let count = (json["clicks"] as? Int) ?? 1
                injector.clickCurrent(button: button, clickCount: count)
            case "cur_down":
                let button = (json["button"] as? String) ?? "left"
                injector.mouseDownCurrent(button: button)
            case "cur_up":
                let button = (json["button"] as? String) ?? "left"
                injector.mouseUpCurrent(button: button)
            case "scroll":
                let dx = (json["dx"] as? Double) ?? 0
                let dy = (json["dy"] as? Double) ?? 0
                injector.scroll(dx: dx, dy: dy)
            case "text":
                if let text = json["text"] as? String {
                    let mods = (json["mods"] as? [String]) ?? []
                    injector.typeText(text, modifiers: mods)
                }
            case "key":
                if let key = json["key"] as? String {
                    let mods = (json["mods"] as? [String]) ?? []
                    injector.sendKey(name: key, modifiers: mods)
                }
            case "action":
                if let action = json["action"] as? String {
                    injector.performSystemAction(action)
                }
            default:
                break
            }
        }
    }

    private static func discoverLocalIPv4Addresses() -> [String] {
        var addresses: [(iface: String, ip: String)] = []
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return [] }
        defer { freeifaddrs(ifaddr) }

        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let cur = ptr {
            let flags = Int32(cur.pointee.ifa_flags)
            let isUp = (flags & IFF_UP) != 0
            let isLoopback = (flags & IFF_LOOPBACK) != 0
            if isUp && !isLoopback, let addr = cur.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) {
                var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                let res = getnameinfo(
                    addr,
                    socklen_t(addr.pointee.sa_len),
                    &hostname,
                    socklen_t(hostname.count),
                    nil,
                    0,
                    NI_NUMERICHOST
                )
                if res == 0 {
                    let ipBytes = hostname.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }
                    let ip = String(decoding: ipBytes, as: UTF8.self)
                    let nameBytes = sequence(first: cur.pointee.ifa_name!, next: { $0.advanced(by: 1) })
                        .prefix(while: { $0.pointee != 0 })
                        .map { UInt8(bitPattern: $0.pointee) }
                    let name = String(decoding: nameBytes, as: UTF8.self)
                    if !ip.hasPrefix("169.254.") {
                        addresses.append((name, ip))
                    }
                }
            }
            ptr = cur.pointee.ifa_next
        }

        // Prioritize en0 (Wi-Fi) and private LAN ranges
        addresses.sort { a, b in
            let scoreA = (a.iface == "en0" ? 0 : 1)
            let scoreB = (b.iface == "en0" ? 0 : 1)
            if scoreA != scoreB { return scoreA < scoreB }
            return a.iface < b.iface
        }
        return addresses.map { $0.ip }
    }
}
