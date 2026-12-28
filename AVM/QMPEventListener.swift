// QMPEventListener.swift
// AVM — Accessible Virtual Machine

import Foundation

/// Listens for the things QEMU reports on its own, such as RESET when the
/// guest restarts (issue 12, 2026-12-27).
///
/// WHY ITS OWN SOCKET: AVM's command socket has one reader, which waits for
/// the reply to each command. Reading events there too would steal those
/// replies (it did, and broke the boot keypress), so AVM never heard events
/// unless one happened to arrive during a command. QEMU gives every QMP
/// monitor its own copy of each event, so this one (qmp-events.sock) only
/// listens. After the handshake it never sends a command.
///
/// It runs on its own thread, which ends when QEMU exits and the socket
/// closes. What it hears is handed to the main actor.
nonisolated enum QMPEventListener {

    static func listen(
        path: String,
        onEvent: @escaping @MainActor @Sendable (String) -> Void,
        onNote: @escaping @MainActor @Sendable (String) -> Void
    ) {
        let thread = Thread {
            let ending = run(path: path, onEvent: onEvent, onNote: onNote)
            Task { @MainActor in onNote(ending) }
        }
        thread.name = "AVM QMP events"
        thread.start()
    }

    /// Returns why it ended, for the log.
    private static func run(
        path: String,
        onEvent: @escaping @MainActor @Sendable (String) -> Void,
        onNote: @escaping @MainActor @Sendable (String) -> Void
    ) -> String {
        // QEMU is already running when this is called, so the socket is
        // there. The retries are for a slow start.
        var connected: Int32?
        for _ in 1...25 {
            connected = connect(to: path)
            if connected != nil { break }
            Thread.sleep(forTimeInterval: 0.2)
        }
        guard let fd = connected else { return "could not connect; restarts won't be noticed" }
        defer { Darwin.close(fd) }

        // QEMU sends events only after this.
        let hello = Array("{\"execute\":\"qmp_capabilities\"}\n".utf8)
        guard Darwin.write(fd, hello, hello.count) == hello.count else {
            return "could not say hello; restarts won't be noticed"
        }
        Task { @MainActor in onNote("listening") }

        var pending = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = Darwin.read(fd, &buffer, buffer.count)
            if count < 0 && errno == EINTR { continue }
            guard count > 0 else { return "ended (the virtual machine stopped)" }
            pending.append(contentsOf: buffer[0..<count])
            while let newline = pending.firstIndex(of: UInt8(ascii: "\n")) {
                let line = Data(pending[pending.startIndex..<newline])
                pending = Data(pending[pending.index(after: newline)...])
                guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                      let name = object["event"] as? String else { continue }
                Task { @MainActor in onEvent(name) }
            }
        }
    }

    private static func connect(to path: String) -> Int32? {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = path.utf8CString
        guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else { return nil }
        withUnsafeMutableBytes(of: &address.sun_path) { target in
            bytes.withUnsafeBytes { target.copyMemory(from: $0) }
        }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        // A write to a QEMU that just died must fail, not end AVM.
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard result == 0 else {
            Darwin.close(fd)
            return nil
        }
        return fd
    }
}
