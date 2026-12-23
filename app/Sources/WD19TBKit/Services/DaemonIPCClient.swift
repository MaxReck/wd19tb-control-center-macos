import Foundation
import Darwin

public enum DaemonIPCMessage: Sendable {
    case snapshot(DaemonSnapshot)
    case button(pressed: Bool, heldMs: Int, reg75: String, ts: Double)
    case gesture(gesture: String, action: String, heldMs: Int, testMode: Bool, ts: Double)
    case dock(connected: Bool, ts: Double)
    case connectionState(connected: Bool)
}

/// Non-blocking Unix domain socket client talking NDJSON with `wd19tb-powerbutton` v2.
public final class DaemonIPCClient: @unchecked Sendable {
    public static let defaultSocketPath = "/var/run/wd19tb-powerbutton.sock"

    private let socketPath: String
    private let queue = DispatchQueue(label: "com.local.wd19tb.ipc", qos: .userInteractive)
    private var fd: Int32 = -1
    private var readSource: DispatchSourceRead?
    private var reconnectTimer: DispatchSourceTimer?
    private var rxBuffer = Data()
    private var running = false
    private let onMessage: @Sendable (DaemonIPCMessage) -> Void

    public init(socketPath: String = defaultSocketPath, onMessage: @escaping @Sendable (DaemonIPCMessage) -> Void) {
        self.socketPath = socketPath
        self.onMessage = onMessage
    }

    public func start() {
        queue.async { [weak self] in
            guard let self, !self.running else { return }
            self.running = true
            self.connectNow()
        }
    }

    public func stop() {
        queue.async { [weak self] in
            guard let self else { return }
            self.running = false
            self.reconnectTimer?.cancel()
            self.reconnectTimer = nil
            self.teardownSocket(notify: false)
        }
    }

    public func requestSnapshot() {
        sendLine(#"{"cmd":"snapshot"}"#)
    }

    public func sendReload() {
        sendLine(#"{"cmd":"reload"}"#)
    }

    public func setTestMode(_ enabled: Bool) {
        sendLine("{\"cmd\":\"set_test_mode\",\"enabled\":\(enabled ? "true" : "false")}")
    }

    public func setCaffeine(_ enabled: Bool) {
        sendLine("{\"cmd\":\"set_caffeine\",\"enabled\":\(enabled ? "true" : "false")}")
    }

    public func triggerAction(_ action: ButtonActionType) {
        sendLine("{\"cmd\":\"trigger_action\",\"action\":\"\(action.rawValue)\"}")
    }

    private func sendLine(_ line: String) {
        queue.async { [weak self] in
            guard let self, self.fd >= 0 else { return }
            guard let data = (line + "\n").data(using: .utf8) else { return }
            let sent = data.withUnsafeBytes { ptr -> Int in
                guard let base = ptr.baseAddress else { return -1 }
                return Darwin.send(self.fd, base, data.count, 0)
            }
            if sent <= 0 {
                self.teardownSocket(notify: true)
                self.scheduleReconnect()
            }
        }
    }

    private func connectNow() {
        guard running, fd < 0 else { return }

        let sock = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard sock >= 0 else {
            scheduleReconnect()
            return
        }
        var one: Int32 = 1
        setsockopt(sock, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(socketPath.utf8)
        guard pathBytes.count < MemoryLayout.size(ofValue: addr.sun_path) else {
            Darwin.close(sock)
            return
        }
        withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
            ptr.withMemoryRebound(to: UInt8.self, capacity: pathBytes.count + 1) { dst in
                for (i, b) in pathBytes.enumerated() { dst[i] = b }
                dst[pathBytes.count] = 0
            }
        }

        let res = withUnsafePointer(to: &addr) { ptr -> Int32 in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.connect(sock, sa, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }

        if res != 0 {
            Darwin.close(sock)
            onMessage(.connectionState(connected: false))
            scheduleReconnect()
            return
        }

        let flags = fcntl(sock, F_GETFL, 0)
        if flags >= 0 { _ = fcntl(sock, F_SETFL, flags | O_NONBLOCK) }

        self.fd = sock
        self.rxBuffer.removeAll(keepingCapacity: true)
        self.reconnectTimer?.cancel()
        self.reconnectTimer = nil

        let src = DispatchSource.makeReadSource(fileDescriptor: sock, queue: queue)
        src.setEventHandler { [weak self] in
            self?.handleReadable()
        }
        src.setCancelHandler {
            Darwin.close(sock)
        }
        self.readSource = src
        src.resume()

        onMessage(.connectionState(connected: true))
    }

    private func handleReadable() {
        guard fd >= 0 else { return }
        var buf = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = Darwin.recv(fd, &buf, buf.count, 0)
            if n > 0 {
                rxBuffer.append(buf, count: n)
                processLines()
            } else if n == 0 {
                teardownSocket(notify: true)
                scheduleReconnect()
                return
            } else {
                if errno == EAGAIN || errno == EWOULDBLOCK {
                    return
                }
                teardownSocket(notify: true)
                scheduleReconnect()
                return
            }
        }
    }

    private func processLines() {
        while let nlIndex = rxBuffer.firstIndex(of: 0x0A) {
            let lineData = rxBuffer.subdata(in: 0..<nlIndex)
            rxBuffer.removeSubrange(0...nlIndex)
            guard !lineData.isEmpty else { continue }
            parseJSONLine(lineData)
        }
    }

    private func parseJSONLine(_ data: Data) {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = obj["type"] as? String else {
            return
        }

        switch type {
        case "snapshot":
            if let snap = try? JSONDecoder().decode(DaemonSnapshot.self, from: data) {
                onMessage(.snapshot(snap))
            }
        case "button":
            let ev = (obj["event"] as? String) ?? ""
            let held = (obj["held_ms"] as? Int) ?? 0
            let reg75 = (obj["reg75"] as? String) ?? ""
            let ts = (obj["ts"] as? Double) ?? Date().timeIntervalSince1970
            onMessage(.button(pressed: ev == "down", heldMs: held, reg75: reg75, ts: ts))
        case "gesture":
            let gesture = (obj["gesture"] as? String) ?? ""
            let action = (obj["action"] as? String) ?? ""
            let held = (obj["held_ms"] as? Int) ?? 0
            let testMode = (obj["test_mode"] as? Bool) ?? false
            let ts = (obj["ts"] as? Double) ?? Date().timeIntervalSince1970
            onMessage(.gesture(gesture: gesture, action: action, heldMs: held, testMode: testMode, ts: ts))
        case "dock":
            let ev = (obj["event"] as? String) ?? ""
            let ts = (obj["ts"] as? Double) ?? Date().timeIntervalSince1970
            onMessage(.dock(connected: ev == "connected", ts: ts))
        default:
            break
        }
    }

    private func teardownSocket(notify: Bool) {
        if let src = readSource {
            readSource = nil
            fd = -1
            src.cancel()
        } else if fd >= 0 {
            Darwin.close(fd)
            fd = -1
        }
        rxBuffer.removeAll(keepingCapacity: true)
        if notify {
            onMessage(.connectionState(connected: false))
        }
    }

    private func scheduleReconnect() {
        guard running, reconnectTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 2.0, repeating: 2.0)
        timer.setEventHandler { [weak self] in
            self?.connectNow()
        }
        self.reconnectTimer = timer
        timer.resume()
    }
}
