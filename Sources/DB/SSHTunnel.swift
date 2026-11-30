import Foundation
import Darwin

/// Local port forwarding through the system `ssh` binary, so ~/.ssh/config,
/// keys, agent and ProxyJump all work exactly as in Terminal.
final class SSHTunnel {
    private var process: Process?
    private(set) var localPort: Int = 0

    /// Asks the user to confirm a host key. Called on the main thread from the
    /// tunnel's background work. Returns true only for an explicit approval.
    static var confirmHostKey: ((_ host: String, _ fingerprints: String) -> Bool)?

    static func freePort() -> Int {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return 0 }
        defer { close(fd) }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, len)
            }
        }
        guard bound == 0 else { return 0 }
        var out = sockaddr_in()
        let ok = withUnsafeMutablePointer(to: &out) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getsockname(fd, $0, &len)
            }
        }
        guard ok == 0 else { return 0 }
        return Int(UInt16(bigEndian: out.sin_port))
    }

    static func isOpen(port: Int) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/nc")
        p.arguments = ["-z", "-G", "1", "127.0.0.1", String(port)]
        p.standardOutput = Pipe()
        p.standardError = Pipe()
        do { try p.run() } catch { return false }
        p.waitUntilExit()
        return p.terminationStatus == 0
    }

    func start(ssh: SSHProfile, remoteHost: String, remotePort: Int) throws -> Int {
        let host = ssh.host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty else {
            throw SidecarError(message: L10n.tr("SSH включён, но хост не указан. Укажите хост или алиас из ~/.ssh/config — либо выключите SSH в профиле."))
        }

        // Verify host keys before ssh runs, so a first-time host is confirmed
        // explicitly instead of trusted automatically, and a changed key blocks
        // the connection instead of being overwritten.
        try verifyHostKeys(ssh: ssh, host: host)

        let port = SSHTunnel.freePort()
        guard port > 0 else { throw SidecarError(message: L10n.tr("Не удалось выделить локальный порт для SSH-туннеля")) }

        var args: [String] = []
        if let config = AppSettings.sshConfigPath {
            args += ["-F", config]
        }
        if !ssh.keyPath.isEmpty {
            args += ["-i", (ssh.keyPath as NSString).expandingTildeInPath]
        }
        if ssh.port != 22 {
            args += ["-p", String(ssh.port)]
        }
        args += [
            "-N",
            "-o", "ExitOnForwardFailure=yes",
            "-o", "BatchMode=yes",
            "-o", "ConnectTimeout=10",
            "-o", "StrictHostKeyChecking=yes",
            "-o", "ServerAliveInterval=30",
            "-L", "127.0.0.1:\(port):\(remoteHost):\(remotePort)",
            ssh.user.isEmpty ? host : "\(ssh.user)@\(host)"
        ]

        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        p.arguments = args
        let errPipe = Pipe()
        p.standardError = errPipe
        p.standardOutput = Pipe()
        try p.run()
        process = p
        localPort = port

        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline {
            if !p.isRunning {
                let data = errPipe.fileHandleForReading.availableData
                let raw = String(data: data, encoding: .utf8) ?? ""
                let msg = cleanError(raw)
                throw SidecarError(message: L10n.fmt("SSH не запустился: %@", msg.isEmpty ? L10n.tr("проверьте ~/.ssh/config") : msg))
            }
            if SSHTunnel.isOpen(port: port) {
                return port
            }
            Thread.sleep(forTimeInterval: 0.25)
        }
        stop()
        throw SidecarError(message: L10n.tr("SSH-туннель не поднялся за 20 секунд"))
    }

    /// ssh prints harmless host-key warnings before the real error.
    private func cleanError(_ raw: String) -> String {
        raw.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("Warning: Permanently added") }
            .joined(separator: " ")
    }

    // MARK: - host keys

    private enum HostKeyState {
        case trusted
        case unknown
        case changed
        case unavailable
    }

    private struct HostKeyCheck {
        let host: String
        let port: Int
        let state: HostKeyState
        /// Lines in known_hosts format for a key the user just approved.
        let scanned: [String]
        /// SHA256 fingerprints, one per line, for the confirmation dialog.
        let fingerprints: String
    }

    /// Where ssh will look for host keys. Usually ~/.ssh/known_hosts, but the
    /// user may override it in ~/.ssh/config, and then appending to the default
    /// file would not help ssh at all.
    private var knownHostsFile: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".ssh/known_hosts")

    /// Checks the target host and any ProxyJump hops. Unknown keys need an
    /// explicit confirmation, changed keys block the connection, and a host
    /// whose key cannot be fetched is never trusted silently.
    private func verifyHostKeys(ssh: SSHProfile, host: String) throws {
        knownHostsFile = try resolveKnownHostsFile(ssh: ssh, name: host)
        var targets: [(host: String, port: Int)] = []
        func add(_ name: String, port explicitPort: Int?) {
            let resolved = resolve(name, ssh: ssh, explicitPort: explicitPort)
            guard !targets.contains(where: { $0.host == resolved.host && $0.port == resolved.port }) else { return }
            targets.append((resolved.host, resolved.port))
            if let jump = resolved.jump, !jump.isEmpty, jump != "none" {
                for hop in jump.split(separator: ",") {
                    add(String(hop), port: nil)
                }
            }
        }
        add(host, port: ssh.port == 22 ? nil : ssh.port)

        let checks = targets.map { checkHost($0.host, port: $0.port) }

        if let changed = checks.first(where: { $0.state == .changed }) {
            throw SidecarError(message: L10n.fmt(
                "Ключ SSH-хоста «%@» не совпадает с сохранённым в known_hosts. Подключение заблокировано. Если хост действительно переустановлен, удалите старый ключ командой ssh-keygen -R %@.",
                displayHost(changed), changed.host))
        }

        let unknown = checks.filter { $0.state == .unknown }
        if !unknown.isEmpty {
            let hosts = unknown.map(displayHost).joined(separator: ", ")
            let fingerprints = unknown
                .map { "\(displayHost($0)):\n\($0.fingerprints)" }
                .joined(separator: "\n\n")
            let ask = { SSHTunnel.confirmHostKey?(hosts, fingerprints) ?? false }
            let approved = Thread.isMainThread ? ask() : DispatchQueue.main.sync(execute: ask)
            guard approved else {
                throw SidecarError(message: L10n.tr("SSH-подключение отменено: ключ хоста не подтверждён"))
            }
            for check in unknown { appendKnownHosts(check.scanned) }
        }

        if let unavailable = checks.first(where: { $0.state == .unavailable }) {
            throw SidecarError(message: L10n.fmt(
                "Не удалось получить ключ SSH-хоста «%@», и его нет в known_hosts. Подключитесь к хосту один раз вручную, чтобы сохранить ключ, и повторите.",
                displayHost(unavailable)))
        }
    }

    private func displayHost(_ check: HostKeyCheck) -> String {
        check.port == 22 ? check.host : "\(check.host):\(check.port)"
    }

    /// `ssh -G` applies ~/.ssh/config, so an alias resolves to the real host,
    /// port and ProxyJump exactly as the final ssh invocation will see them.
    private func resolve(_ name: String, ssh: SSHProfile,
                         explicitPort: Int?) -> (host: String, port: Int, jump: String?) {
        var args: [String] = []
        if let config = AppSettings.sshConfigPath { args += ["-F", config] }
        if let explicitPort { args += ["-p", String(explicitPort)] }
        if !ssh.keyPath.isEmpty { args += ["-i", (ssh.keyPath as NSString).expandingTildeInPath] }
        args += ["-G", name]
        let result = SSHTunnel.run("/usr/bin/ssh", args)
        var host = name
        var port = explicitPort ?? 22
        var jump: String?
        for line in result.out.components(separatedBy: .newlines) {
            let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { continue }
            switch parts[0] {
            case "hostname": host = parts[1]
            case "port": port = Int(parts[1]) ?? port
            case "proxyjump": jump = parts[1]
            default: break
            }
        }
        return (host, port, jump)
    }

    private func knownHostsURL() -> URL {
        knownHostsFile
    }

    private func resolveKnownHostsFile(ssh: SSHProfile, name: String) throws -> URL {
        let fallback = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".ssh/known_hosts")
        var args: [String] = []
        if let config = AppSettings.sshConfigPath { args += ["-F", config] }
        if !ssh.keyPath.isEmpty { args += ["-i", (ssh.keyPath as NSString).expandingTildeInPath] }
        args += ["-G", name]
        let result = SSHTunnel.run("/usr/bin/ssh", args)
        for line in result.out.components(separatedBy: .newlines) {
            let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
            guard parts.count == 2, parts[0] == "userknownhostsfile" else { continue }
            let first = parts[1].split(separator: " ").first.map(String.init) ?? parts[1]
            if first == "none" {
                throw SidecarError(message: L10n.tr(
                    "В конфигурации SSH отключён known_hosts (UserKnownHostsFile none). Проверка ключа хоста невозможна — включите known_hosts и повторите."))
            }
            if !first.isEmpty {
                return URL(fileURLWithPath: (first as NSString).expandingTildeInPath)
            }
        }
        return fallback
    }

    private func knownHostsEntries(_ key: String) -> [String] {
        let path = knownHostsURL().path
        guard FileManager.default.fileExists(atPath: path) else { return [] }
        let result = SSHTunnel.run("/usr/bin/ssh-keygen", ["-F", key, "-f", path])
        return result.out.components(separatedBy: .newlines)
            .filter { !$0.isEmpty && !$0.hasPrefix("#") && !$0.hasPrefix("@") }
    }

    private func scanHost(_ host: String, port: Int) -> [String] {
        let result = SSHTunnel.run("/usr/bin/ssh-keyscan",
                                   ["-T", "8", "-p", String(port), host])
        return result.out.components(separatedBy: .newlines)
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }
    }

    private func keyMaterial(_ line: String) -> String? {
        let parts = line.split(separator: " ").map(String.init)
        guard parts.count >= 3 else { return nil }
        return parts[1] + " " + parts[2]
    }

    private func checkHost(_ host: String, port: Int) -> HostKeyCheck {
        let key = port == 22 ? host : "[\(host)]:\(port)"
        let known = knownHostsEntries(key)
        let scanned = scanHost(host, port: port)
        let knownKeys = Set(known.compactMap(keyMaterial))
        let scannedKeys = Set(scanned.compactMap(keyMaterial))

        if scanned.isEmpty {
            return HostKeyCheck(host: host, port: port,
                                state: knownKeys.isEmpty ? .unavailable : .trusted,
                                scanned: [], fingerprints: "")
        }
        if knownKeys.isEmpty {
            return HostKeyCheck(host: host, port: port, state: .unknown,
                                scanned: scanned, fingerprints: fingerprints(scanned))
        }
        if knownKeys.isDisjoint(with: scannedKeys) {
            return HostKeyCheck(host: host, port: port, state: .changed,
                                scanned: [], fingerprints: "")
        }
        return HostKeyCheck(host: host, port: port, state: .trusted,
                            scanned: [], fingerprints: "")
    }

    private func fingerprints(_ lines: [String]) -> String {
        lines.compactMap { line -> String? in
            let result = SSHTunnel.run("/usr/bin/ssh-keygen", ["-lf", "-"], stdin: line + "\n")
            let parts = result.out.split(separator: " ").map(String.init)
            guard parts.count >= 2 else { return nil }
            let rest = parts.dropFirst(2).joined(separator: " ")
            return rest.isEmpty ? parts[1] : "\(parts[1]) \(rest)"
        }.joined(separator: "\n")
    }

    private func appendKnownHosts(_ lines: [String]) {
        guard !lines.isEmpty else { return }
        let url = knownHostsURL()
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        let text = lines.joined(separator: "\n") + "\n"
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: Data(text.utf8))
        } else {
            try? text.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    @discardableResult
    private static func run(_ path: String, _ args: [String],
                            stdin: String? = nil) -> (status: Int32, out: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let outPipe = Pipe()
        let errPipe = Pipe()
        p.standardOutput = outPipe
        p.standardError = errPipe
        if let stdin {
            let inPipe = Pipe()
            p.standardInput = inPipe
            try? p.run()
            inPipe.fileHandleForWriting.write(Data(stdin.utf8))
            try? inPipe.fileHandleForWriting.close()
        } else {
            p.standardInput = FileHandle.nullDevice
            do { try p.run() } catch { return (1, "") }
        }
        let data = outPipe.fileHandleForReading.readDataToEndOfFile()
        _ = errPipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(data: data, encoding: .utf8) ?? "")
    }

    func stop() {        process?.terminate()
        process = nil
        localPort = 0
    }

    deinit {
        process?.terminate()
    }
}
