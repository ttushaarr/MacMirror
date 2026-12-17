import Foundation
import Network
import CryptoKit
import os

struct ConnectedClientInfo: Identifiable, Sendable {
    let id: UUID
    let remoteAddress: String
    let deviceName: String
    let connectedAt: Date
}

/// Combined single-port HTTP static server (for the Tablet PWA) and RFC 6455 WebSocket server (for streaming frames & receiving touch/keyboard events).
final class WebSocketHTTPServer: @unchecked Sendable {
    private let networkQueue = DispatchQueue(label: "com.macmirror.network", qos: .userInteractive)
    private var listener: NWListener?
    private let stateLock = OSAllocatedUnfairLock(initialState: ServerState())

    private struct ServerState {
        var connections: [UUID: ClientSession] = [:]
        var pinCode: String = ""
        var requirePin: Bool = true
        var displayWidth: Int = 1728
        var displayHeight: Int = 1117
        var hostName: String = Host.current().localizedName ?? "My Mac"
        var latestFrame: Data?
    }

    var onClientsChanged: (@Sendable ([ConnectedClientInfo]) -> Void)?
    var onControlMessage: (@Sendable ([String: Any]) -> Void)?
    var onServerError: (@Sendable (String) -> Void)?

    private lazy var tabletHTMLData: Data = {
        if let url = Bundle.module.url(forResource: "tablet", withExtension: "html"),
           let data = try? Data(contentsOf: url) {
            return data
        }
        return Data("<html><body><h1>MacMirror</h1><p>tablet.html resource missing.</p></body></html>".utf8)
    }()

    func updateConfig(pinCode: String, requirePin: Bool, width: Int, height: Int) {
        let sessionsToNotify = stateLock.withLock { state -> [ClientSession] in
            state.pinCode = pinCode
            state.requirePin = requirePin
            state.displayWidth = width
            state.displayHeight = height
            return Array(state.connections.values)
        }
        let metaPayload = makeJSONText([
            "type": "meta",
            "width": width,
            "height": height
        ])
        for session in sessionsToNotify where session.isAuthenticated {
            session.sendText(metaPayload)
        }
    }

    func start(port: UInt16) throws {
        stop()

        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        if let tcpOptions = params.defaultProtocolStack.transportProtocol as? NWProtocolTCP.Options {
            tcpOptions.noDelay = true
            tcpOptions.enableKeepalive = true
            tcpOptions.keepaliveIdle = 10
            tcpOptions.keepaliveInterval = 5
            tcpOptions.keepaliveCount = 3
        }

        let nwPort = NWEndpoint.Port(rawValue: port) ?? 8420
        let newListener = try NWListener(using: params, on: nwPort)
        let serviceName = stateLock.withLock { $0.hostName }
        newListener.service = NWListener.Service(name: serviceName, type: "_macmirror._tcp")

        newListener.stateUpdateHandler = { [weak self] state in
            if case .failed(let error) = state {
                self?.onServerError?(error.localizedDescription)
            }
        }

        newListener.newConnectionHandler = { [weak self] connection in
            self?.handleNewConnection(connection)
        }

        newListener.start(queue: networkQueue)
        self.listener = newListener
    }

    func stop() {
        listener?.cancel()
        listener = nil
        let all = stateLock.withLock { state -> [ClientSession] in
            let vals = Array(state.connections.values)
            state.connections.removeAll()
            return vals
        }
        all.forEach { $0.close() }
        notifyClientsChanged()
    }

    func disconnectAllClients() {
        let all = stateLock.withLock { state -> [ClientSession] in
            let vals = Array(state.connections.values)
            state.connections.removeAll()
            return vals
        }
        all.forEach { $0.close() }
        notifyClientsChanged()
    }

    func broadcastFrame(_ jpegData: Data) {
        let targets = stateLock.withLock { state -> [ClientSession] in
            state.latestFrame = jpegData
            return state.connections.values.filter { $0.isWebSocket && $0.isAuthenticated }
        }
        for session in targets {
            session.sendVideoFrameIfReady(jpegData)
        }
    }

    // MARK: - Connection Lifecycle

    private func handleNewConnection(_ connection: NWConnection) {
        let session = ClientSession(
            connection: connection,
            queue: networkQueue,
            onHTTPRequest: { [weak self] session, request in
                self?.handleHTTP(session: session, request: request)
            },
            onWSMessage: { [weak self] session, text in
                self?.handleWSMessage(session: session, text: text)
            },
            onClosed: { [weak self] id in
                self?.removeSession(id: id)
            }
        )

        stateLock.withLock {
            $0.connections[session.id] = session
        }
        session.start()
    }

    private func removeSession(id: UUID) {
        let removedWasAuthed = stateLock.withLock { state -> Bool in
            let old = state.connections.removeValue(forKey: id)
            return old?.isAuthenticated == true
        }
        if removedWasAuthed {
            notifyClientsChanged()
        }
    }

    private func notifyClientsChanged() {
        let list = stateLock.withLock { state in
            state.connections.values
                .filter { $0.isWebSocket && $0.isAuthenticated }
                .map {
                    ConnectedClientInfo(
                        id: $0.id,
                        remoteAddress: $0.remoteAddress,
                        deviceName: $0.deviceName,
                        connectedAt: $0.connectedAt
                    )
                }
                .sorted { $0.connectedAt < $1.connectedAt }
        }
        onClientsChanged?(list)
    }

    // MARK: - HTTP Handling & WebSocket Upgrade

    private func handleHTTP(session: ClientSession, request: HTTPRequestHead) {
        let isUpgrade = request.headers["upgrade"]?.lowercased() == "websocket"
        if isUpgrade, let wsKey = request.headers["sec-websocket-key"] {
            let magic = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
            let digest = Insecure.SHA1.hash(data: Data((wsKey + magic).utf8))
            let acceptKey = Data(digest).base64EncodedString()

            let response =
                "HTTP/1.1 101 Switching Protocols\r\n" +
                "Upgrade: websocket\r\n" +
                "Connection: Upgrade\r\n" +
                "Sec-WebSocket-Accept: \(acceptKey)\r\n\r\n"

            session.upgradeToWebSocket(handshakeResponse: Data(response.utf8))

            let snapshot = stateLock.withLock { ($0.requirePin, $0.displayWidth, $0.displayHeight, $0.hostName, $0.latestFrame) }
            if !snapshot.0 {
                session.markAuthenticated(deviceName: "Tablet")
                notifyClientsChanged()
            }

            let hello = makeJSONText([
                "type": "hello",
                "pinRequired": snapshot.0,
                "width": snapshot.1,
                "height": snapshot.2,
                "hostName": snapshot.3
            ])
            session.sendText(hello)

            if !snapshot.0, let frame = snapshot.4 {
                session.sendVideoFrameIfReady(frame)
            }
            return
        }

        let path = request.path.split(separator: "?").first.map(String.init) ?? "/"
        switch path {
        case "/", "/index.html":
            session.sendHTTP(status: "200 OK", contentType: "text/html; charset=utf-8", body: tabletHTMLData)
        case "/manifest.json":
            let manifest = """
            {
              "name": "MacMirror",
              "short_name": "MacMirror",
              "description": "Mirror and control your Mac from your tablet",
              "start_url": "/",
              "display": "standalone",
              "background_color": "#0b0d12",
              "theme_color": "#0b0d12",
              "icons": [
                {
                  "src": "/icon.svg",
                  "sizes": "any",
                  "type": "image/svg+xml",
                  "purpose": "any maskable"
                }
              ]
            }
            """
            session.sendHTTP(status: "200 OK", contentType: "application/manifest+json; charset=utf-8", body: Data(manifest.utf8))
        case "/icon.svg":
            let svg = """
            <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 128 128">
              <defs>
                <linearGradient id="g" x1="0" y1="0" x2="1" y2="1">
                  <stop offset="0%" stop-color="#3b82f6"/>
                  <stop offset="100%" stop-color="#8b5cf6"/>
                </linearGradient>
              </defs>
              <rect width="128" height="128" rx="28" fill="#0f172a"/>
              <rect x="16" y="24" width="96" height="64" rx="10" fill="url(#g)"/>
              <rect x="22" y="30" width="84" height="52" rx="6" fill="#0b1120"/>
              <circle cx="64" cy="56" r="10" fill="#60a5fa" opacity="0.9"/>
              <path d="M44 98h40l6 8H38z" fill="#94a3b8"/>
            </svg>
            """
            session.sendHTTP(status: "200 OK", contentType: "image/svg+xml", body: Data(svg.utf8))
        case "/health":
            session.sendHTTP(status: "200 OK", contentType: "application/json", body: Data("{\"ok\":true}".utf8))
        default:
            session.sendHTTP(status: "404 Not Found", contentType: "text/plain", body: Data("Not Found".utf8))
        }
    }

    // MARK: - WebSocket Message Handling

    private func handleWSMessage(session: ClientSession, text: String) {
        guard let data = text.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = json["type"] as? String else {
            return
        }

        if type == "auth" {
            let providedPin = (json["pin"] as? String) ?? ""
            let device = (json["device"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let safeDevice = (device?.isEmpty == false) ? device! : "Android Tablet"

            let (ok, width, height, latestFrame) = stateLock.withLock { state -> (Bool, Int, Int, Data?) in
                let valid = !state.requirePin || providedPin == state.pinCode
                return (valid, state.displayWidth, state.displayHeight, state.latestFrame)
            }

            if ok {
                session.markAuthenticated(deviceName: safeDevice)
                notifyClientsChanged()
                session.sendText(makeJSONText([
                    "type": "auth_ok",
                    "width": width,
                    "height": height
                ]))
                if let frame = latestFrame {
                    session.sendVideoFrameIfReady(frame)
                }
            } else {
                session.sendText(makeJSONText([
                    "type": "auth_err",
                    "message": "Incorrect PIN. Check your Mac screen."
                ]))
            }
            return
        }

        guard session.isAuthenticated else { return }

        if type == "ping" {
            session.sendText(makeJSONText(["type": "pong", "t": json["t"] ?? 0]))
            return
        }

        onControlMessage?(json)
    }

    private func makeJSONText(_ dict: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: dict),
              let s = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return s
    }
}

// MARK: - Per-Connection Session & RFC 6455 Framing

private struct HTTPRequestHead {
    let method: String
    let path: String
    let headers: [String: String]
}

private final class ClientSession: @unchecked Sendable {
    let id = UUID()
    let connectedAt = Date()
    let remoteAddress: String

    private let connection: NWConnection
    private let queue: DispatchQueue
    private let lock = OSAllocatedUnfairLock(initialState: SessionState())

    private let onHTTPRequest: (ClientSession, HTTPRequestHead) -> Void
    private let onWSMessage: (ClientSession, String) -> Void
    private let onClosed: (UUID) -> Void

    private struct SessionState {
        var isWebSocket = false
        var isAuthenticated = false
        var deviceName = "Tablet"
        var buffer = Data()
        var isClosed = false
        var isSendingVideoFrame = false
        var fragmentedTextBuffer = Data()
        var isCollectingFragmentedText = false
    }

    var isWebSocket: Bool { lock.withLock { $0.isWebSocket } }
    var isAuthenticated: Bool { lock.withLock { $0.isAuthenticated } }
    var deviceName: String { lock.withLock { $0.deviceName } }

    init(
        connection: NWConnection,
        queue: DispatchQueue,
        onHTTPRequest: @escaping (ClientSession, HTTPRequestHead) -> Void,
        onWSMessage: @escaping (ClientSession, String) -> Void,
        onClosed: @escaping (UUID) -> Void
    ) {
        self.connection = connection
        self.queue = queue
        self.onHTTPRequest = onHTTPRequest
        self.onWSMessage = onWSMessage
        self.onClosed = onClosed

        switch connection.endpoint {
        case .hostPort(let host, _):
            self.remoteAddress = "\(host)"
        default:
            self.remoteAddress = "Local Network"
        }
    }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .failed, .cancelled:
                self.markClosedAndNotify()
            default:
                break
            }
        }
        connection.start(queue: queue)
        receiveLoop()
    }

    func close() {
        let shouldCancel = lock.withLock { state -> Bool in
            if state.isClosed { return false }
            state.isClosed = true
            return true
        }
        if shouldCancel {
            connection.cancel()
        }
    }

    func markAuthenticated(deviceName: String) {
        lock.withLock {
            $0.isAuthenticated = true
            $0.deviceName = deviceName
        }
    }

    func upgradeToWebSocket(handshakeResponse: Data) {
        lock.withLock {
            $0.isWebSocket = true
        }
        queue.async { [weak self] in
            guard let self, !self.lock.withLock({ $0.isClosed }) else { return }
            self.connection.send(content: handshakeResponse, completion: .contentProcessed { _ in })
        }
    }

    func sendHTTP(status: String, contentType: String, body: Data) {
        let header =
            "HTTP/1.1 \(status)\r\n" +
            "Content-Type: \(contentType)\r\n" +
            "Content-Length: \(body.count)\r\n" +
            "Cache-Control: no-store\r\n" +
            "Connection: close\r\n\r\n"
        var full = Data(header.utf8)
        full.append(body)
        let payload = full
        queue.async { [weak self] in
            guard let self, !self.lock.withLock({ $0.isClosed }) else { return }
            self.connection.send(content: payload, completion: .contentProcessed { [weak self] _ in
                self?.close()
            })
        }
    }

    func sendText(_ text: String) {
        let closed = lock.withLock { $0.isClosed }
        guard !closed else { return }
        let frame = encodeWSFrame(opcode: 0x1, payload: Data(text.utf8))
        queue.async { [weak self] in
            guard let self, !self.lock.withLock({ $0.isClosed }) else { return }
            self.connection.send(content: frame, completion: .contentProcessed { [weak self] error in
                if error != nil {
                    self?.close()
                }
            })
        }
    }

    func sendVideoFrameIfReady(_ jpegData: Data) {
        let canSend = lock.withLock { state -> Bool in
            guard !state.isClosed, state.isWebSocket, state.isAuthenticated, !state.isSendingVideoFrame else {
                return false
            }
            state.isSendingVideoFrame = true
            return true
        }
        guard canSend else { return }

        let frame = encodeWSFrame(opcode: 0x2, payload: jpegData)
        queue.async { [weak self] in
            guard let self else { return }
            let closed = self.lock.withLock { $0.isClosed }
            guard !closed else {
                self.lock.withLock { $0.isSendingVideoFrame = false }
                return
            }
            self.connection.send(content: frame, completion: .contentProcessed { [weak self] error in
                guard let self else { return }
                self.lock.withLock { $0.isSendingVideoFrame = false }
                if error != nil {
                    self.close()
                }
            })
        }
    }

    // MARK: - Receiving & Parsing

    private func receiveLoop() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                self.processIncoming(data)
            }
            if isComplete || error != nil {
                self.markClosedAndNotify()
                self.connection.cancel()
                return
            }
            self.receiveLoop()
        }
    }

    private func markClosedAndNotify() {
        let notify = lock.withLock { state -> Bool in
            if state.isClosed { return false }
            state.isClosed = true
            return true
        }
        if notify {
            onClosed(id)
        }
    }

    private func processIncoming(_ chunk: Data) {
        let isWS = lock.withLock { state -> Bool in
            state.buffer.append(chunk)
            return state.isWebSocket
        }

        if !isWS {
            if let head = tryPopHTTPRequest() {
                onHTTPRequest(self, head)
                // If upgraded to WebSocket, drain any leftover bytes as WS frames
                let nowWS = lock.withLock { $0.isWebSocket }
                if nowWS {
                    drainWebSocketFrames()
                }
            }
        } else {
            drainWebSocketFrames()
        }
    }

    private func tryPopHTTPRequest() -> HTTPRequestHead? {
        let delimiter = Data("\r\n\r\n".utf8)
        let headerData: Data? = lock.withLock { state in
            guard let range = state.buffer.range(of: delimiter) else { return nil }
            let head = state.buffer.subdata(in: 0..<range.lowerBound)
            state.buffer.removeSubrange(0..<range.upperBound)
            return head
        }
        guard let headerData, let headerStr = String(data: headerData, encoding: .utf8) else { return nil }
        let lines = headerStr.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return nil }
        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else { return nil }

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            if let colon = line.firstIndex(of: ":") {
                let k = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                let v = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                headers[k] = v
            }
        }
        return HTTPRequestHead(method: String(parts[0]), path: String(parts[1]), headers: headers)
    }

    private func drainWebSocketFrames() {
        while true {
            enum ParseResult {
                case needMore
                case protocolError
                case frame(fin: Bool, opcode: UInt8, payload: Data)
            }

            let parsed: ParseResult = lock.withLock { state in
                let buf = state.buffer
                guard buf.count >= 2 else { return .needMore }

                let b0 = buf[buf.startIndex]
                let b1 = buf[buf.startIndex + 1]
                let fin = (b0 & 0x80) != 0
                let opcode = b0 & 0x0F
                let masked = (b1 & 0x80) != 0
                var length = UInt64(b1 & 0x7F)
                var offset = 2

                if length == 126 {
                    guard buf.count >= offset + 2 else { return .needMore }
                    length = (UInt64(buf[buf.startIndex + offset]) << 8) | UInt64(buf[buf.startIndex + offset + 1])
                    offset += 2
                } else if length == 127 {
                    guard buf.count >= offset + 8 else { return .needMore }
                    length = 0
                    for i in 0..<8 {
                        length = (length << 8) | UInt64(buf[buf.startIndex + offset + i])
                    }
                    offset += 8
                }

                // Sanity cap (2 MB) for client control messages
                guard length <= 2 * 1024 * 1024 else { return .protocolError }

                var maskKey: [UInt8] = []
                if masked {
                    guard buf.count >= offset + 4 else { return .needMore }
                    maskKey = [
                        buf[buf.startIndex + offset],
                        buf[buf.startIndex + offset + 1],
                        buf[buf.startIndex + offset + 2],
                        buf[buf.startIndex + offset + 3]
                    ]
                    offset += 4
                }

                let totalNeeded = offset + Int(length)
                guard buf.count >= totalNeeded else { return .needMore }

                var payload = buf.subdata(in: (buf.startIndex + offset)..<(buf.startIndex + totalNeeded))
                state.buffer.removeSubrange(0..<totalNeeded)

                if masked {
                    let count = payload.count
                    payload.withUnsafeMutableBytes { rawPtr in
                        guard let bytes = rawPtr.bindMemory(to: UInt8.self).baseAddress else { return }
                        for i in 0..<count {
                            bytes[i] ^= maskKey[i & 3]
                        }
                    }
                }

                return .frame(fin: fin, opcode: opcode, payload: payload)
            }

            switch parsed {
            case .needMore:
                return
            case .protocolError:
                close()
                return
            case .frame(let fin, let opcode, let payload):
                switch opcode {
                case 0x8: // Close
                    let closeFrame = encodeWSFrame(opcode: 0x8, payload: Data())
                    queue.async { [weak self] in
                        self?.connection.send(content: closeFrame, completion: .contentProcessed { [weak self] _ in
                            self?.close()
                        })
                    }
                    return
                case 0x9: // Ping -> Pong
                    let pong = encodeWSFrame(opcode: 0xA, payload: payload)
                    queue.async { [weak self] in
                        self?.connection.send(content: pong, completion: .contentProcessed { _ in })
                    }
                case 0xA: // Pong
                    break
                case 0x1: // Text
                    if fin {
                        if let text = String(data: payload, encoding: .utf8) {
                            onWSMessage(self, text)
                        }
                    } else {
                        lock.withLock {
                            $0.isCollectingFragmentedText = true
                            $0.fragmentedTextBuffer = payload
                        }
                    }
                case 0x0: // Continuation
                    let completed: Data? = lock.withLock { state in
                        guard state.isCollectingFragmentedText else { return nil }
                        state.fragmentedTextBuffer.append(payload)
                        if fin {
                            let full = state.fragmentedTextBuffer
                            state.fragmentedTextBuffer.removeAll()
                            state.isCollectingFragmentedText = false
                            return full
                        }
                        return nil
                    }
                    if let completed, let text = String(data: completed, encoding: .utf8) {
                        onWSMessage(self, text)
                    }
                default:
                    break
                }
            }
        }
    }

    private func encodeWSFrame(opcode: UInt8, payload: Data) -> Data {
        var header = Data()
        header.append(0x80 | opcode)
        let len = payload.count
        if len < 126 {
            header.append(UInt8(len))
        } else if len <= 65535 {
            header.append(126)
            header.append(UInt8((len >> 8) & 0xFF))
            header.append(UInt8(len & 0xFF))
        } else {
            header.append(127)
            let len64 = UInt64(len)
            for shift in stride(from: 56, through: 0, by: -8) {
                header.append(UInt8((len64 >> shift) & 0xFF))
            }
        }
        var frame = Data(capacity: header.count + payload.count)
        frame.append(header)
        frame.append(payload)
        return frame
    }
}
