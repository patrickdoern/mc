import CLibSSH2
import Foundation

final class SSHSession {
    private(set) var handle: OpaquePointer
    private var socketDescriptor: Int32
    private let interaction: SSHInteraction
    private var jumpProcess: Process?

    private static let initialized: Bool = {
        libssh2_init(0)
        return true
    }()

    /// Der Server hat nach den Schlüsselversuchen getrennt, meist wegen MaxAuthTries. `entry` ist das bereits
    /// eingegebene Passwort, damit beim zweiten Anlauf nicht erneut gefragt wird.
    private struct PublicKeyAttemptsExhausted: Error { let entry: PasswordEntry? }
    private struct ConnectionLost: Error {}

    init(settings: SSHSettings, interaction: SSHInteraction) throws {
        _ = Self.initialized
        self.interaction = interaction
        (socketDescriptor, jumpProcess, handle) = try Self.open(settings)
        var tryPublicKeys = true
        var carried: PasswordEntry?
        while true {
            do {
                guard libssh2_session_handshake(handle, socketDescriptor) == 0 else { throw lastError("Handshake") }
                try verifyHostKey(settings)
                try authenticate(settings, tryPublicKeys: tryPublicKeys, carried: carried)
                return
            } catch let exhausted as PublicKeyAttemptsExhausted where tryPublicKeys {
                // Viele Schlüssel im Agent (z. B. 1Password) verbrauchen die erlaubten Fehlversuche, bevor das
                // Passwort an der Reihe ist. Dann neu verbinden und direkt mit Passwort anmelden.
                disconnect()
                tryPublicKeys = false
                carried = exhausted.entry
                (socketDescriptor, jumpProcess, handle) = try Self.open(settings)
            } catch {
                disconnect()
                throw error
            }
        }
    }

    private static func open(_ settings: SSHSettings) throws -> (Int32, Process?, OpaquePointer) {
        var descriptor: Int32
        var process: Process?
        if let jump = settings.proxyJump {
            (descriptor, process) = try connectViaJump(jump, settings: settings)
        } else {
            descriptor = try connectSocket(host: settings.hostName, port: settings.port)
        }
        guard let handle = libssh2_session_init_ex(nil, nil, nil, nil) else {
            Darwin.close(descriptor)
            process?.terminate()
            throw FileError(localized("SSH-Sitzung konnte nicht angelegt werden"))
        }
        libssh2_session_set_blocking(handle, 1)
        libssh2_session_set_timeout(handle, 30_000)
        return (descriptor, process, handle)
    }

    func disconnect() {
        libssh2_session_disconnect_ex(handle, SSH_DISCONNECT_BY_APPLICATION, "bye", "")
        libssh2_session_free(handle)
        Darwin.close(socketDescriptor)
        jumpProcess?.terminate()
    }

    func lastError(_ context: String) -> FileError {
        var message: UnsafeMutablePointer<CChar>?
        var length: Int32 = 0
        libssh2_session_last_error(handle, &message, &length, 0)
        return FileError("\(context): \(message.map { String(cString: $0) } ?? localized("unbekannter Fehler"))")
    }

    /// Tunnelt die Verbindung über `ssh -W`, damit ProxyJump-Ketten (auch mit eigener Konfiguration) wie bei OpenSSH funktionieren.
    private static func connectViaJump(_ jump: String, settings: SSHSettings) throws -> (Int32, Process) {
        var pair: [Int32] = [0, 0]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0 else { throw FileError(localized("Socket für ProxyJump konnte nicht angelegt werden")) }
        var hops = jump.split(separator: ",").map(String.init)
        let last = hops.removeLast()
        var arguments = ["-o", "BatchMode=yes", "-o", "ClearAllForwardings=yes", "-W", "\(settings.hostName):\(settings.port)"]
        if let config = ProcessInfo.processInfo.environment["MC_SSH_CONFIG"] { arguments += ["-F", config] }
        if !hops.isEmpty { arguments += ["-J", hops.joined(separator: ",")] }
        arguments.append(last)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        process.arguments = arguments
        let child = FileHandle(fileDescriptor: pair[1], closeOnDealloc: false)
        process.standardInput = child
        process.standardOutput = child
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch {
            Darwin.close(pair[0]); Darwin.close(pair[1])
            throw FileError(localized("ssh für ProxyJump konnte nicht gestartet werden"))
        }
        Darwin.close(pair[1])
        var noSigPipe: Int32 = 1
        setsockopt(pair[0], SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        return (pair[0], process)
    }

    private static func connectSocket(host: String, port: Int) throws -> Int32 {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        var result: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, String(port), &hints, &result) == 0, let first = result else { throw FileError(localized("Host nicht gefunden: %@", host as NSString)) }
        defer { freeaddrinfo(result) }
        var current: UnsafeMutablePointer<addrinfo>? = first
        while let info = current {
            if let descriptor = connect(info.pointee, timeout: 10_000) { return descriptor }
            current = info.pointee.ai_next
        }
        throw FileError(localized("Verbindung zu %@:%ld fehlgeschlagen", host as NSString, port))
    }

    private static func connect(_ info: addrinfo, timeout: Int32) -> Int32? {
        let descriptor = socket(info.ai_family, info.ai_socktype, info.ai_protocol)
        guard descriptor >= 0 else { return nil }
        var noSigPipe: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        let flags = fcntl(descriptor, F_GETFL)
        _ = fcntl(descriptor, F_SETFL, flags | O_NONBLOCK)
        if Darwin.connect(descriptor, info.ai_addr, info.ai_addrlen) != 0 {
            var poller = pollfd(fd: descriptor, events: Int16(POLLOUT), revents: 0)
            var failure: Int32 = 0
            var size = socklen_t(MemoryLayout<Int32>.size)
            guard errno == EINPROGRESS, poll(&poller, 1, timeout) == 1,
                  getsockopt(descriptor, SOL_SOCKET, SO_ERROR, &failure, &size) == 0, failure == 0 else {
                Darwin.close(descriptor)
                return nil
            }
        }
        _ = fcntl(descriptor, F_SETFL, flags)
        return descriptor
    }

    private func verifyHostKey(_ settings: SSHSettings) throws {
        var length = 0
        var keyType: Int32 = 0
        guard let key = libssh2_session_hostkey(handle, &length, &keyType), let hosts = libssh2_knownhost_init(handle) else { throw lastError(localized("Hostkey")) }
        defer { libssh2_knownhost_free(hosts) }
        _ = libssh2_knownhost_readfile(hosts, settings.knownHostsFile, LIBSSH2_KNOWNHOST_FILE_OPENSSH)
        let knownHostsType = Self.knownHostsKeyType(keyType)
        let mask = LIBSSH2_KNOWNHOST_TYPE_PLAIN | LIBSSH2_KNOWNHOST_KEYENC_RAW | knownHostsType
        let port: Int32 = settings.port == 22 ? -1 : Int32(settings.port)
        var match: UnsafeMutablePointer<libssh2_knownhost>?
        switch libssh2_knownhost_checkp(hosts, settings.hostName, port, key, length, mask, &match) {
        case LIBSSH2_KNOWNHOST_CHECK_MATCH:
            return
        case LIBSSH2_KNOWNHOST_CHECK_MISMATCH:
            throw FileError(localized("Der Hostkey von %@ hat sich geändert. Verbindung abgebrochen.", settings.hostName as NSString))
        default:
            let name = settings.port == 22 ? settings.hostName : "[\(settings.hostName)]:\(settings.port)"
            guard interaction.trustUnknownHost(name, keyType: Self.keyTypeName(keyType), fingerprint: fingerprint()) else { throw OperationAborted() }
            try remember(hosts, name: name, key: key, length: length, mask: mask, file: settings.knownHostsFile)
        }
    }

    private func remember(_ hosts: OpaquePointer, name: String, key: UnsafePointer<CChar>, length: Int, mask: Int32, file: String) throws {
        var stored: UnsafeMutablePointer<libssh2_knownhost>?
        guard libssh2_knownhost_addc(hosts, name, nil, key, length, nil, 0, mask, &stored) == 0, let stored else { throw lastError("known_hosts") }
        var buffer = [CChar](repeating: 0, count: 2048)
        var written = 0
        guard libssh2_knownhost_writeline(hosts, stored, &buffer, buffer.count, &written, LIBSSH2_KNOWNHOST_FILE_OPENSSH) == 0 else { throw lastError("known_hosts") }
        let line = String(cString: buffer)
        try FileManager.default.createDirectory(atPath: PosixPath.parent(file), withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: file) { FileManager.default.createFile(atPath: file, contents: nil, attributes: [.posixPermissions: 0o600]) }
        let output = try FileHandle(forWritingTo: URL(fileURLWithPath: file))
        defer { try? output.close() }
        try output.seekToEnd()
        try output.write(contentsOf: Data(line.utf8))
    }

    private func fingerprint() -> String {
        guard let hash = libssh2_hostkey_hash(handle, LIBSSH2_HOSTKEY_HASH_SHA256) else { return "unbekannt" }
        let data = Data(bytes: hash, count: 32)
        return "SHA256:" + data.base64EncodedString().replacingOccurrences(of: "=", with: "")
    }

    private static func knownHostsKeyType(_ type: Int32) -> Int32 {
        switch type {
        case LIBSSH2_HOSTKEY_TYPE_RSA: return LIBSSH2_KNOWNHOST_KEY_SSHRSA
        case LIBSSH2_HOSTKEY_TYPE_DSS: return LIBSSH2_KNOWNHOST_KEY_SSHDSS
        case LIBSSH2_HOSTKEY_TYPE_ECDSA_256: return LIBSSH2_KNOWNHOST_KEY_ECDSA_256
        case LIBSSH2_HOSTKEY_TYPE_ECDSA_384: return LIBSSH2_KNOWNHOST_KEY_ECDSA_384
        case LIBSSH2_HOSTKEY_TYPE_ECDSA_521: return LIBSSH2_KNOWNHOST_KEY_ECDSA_521
        default: return LIBSSH2_KNOWNHOST_KEY_ED25519
        }
    }

    private static func keyTypeName(_ type: Int32) -> String {
        switch type {
        case LIBSSH2_HOSTKEY_TYPE_RSA: return "RSA"
        case LIBSSH2_HOSTKEY_TYPE_DSS: return "DSA"
        case LIBSSH2_HOSTKEY_TYPE_ED25519: return "ED25519"
        default: return "ECDSA"
        }
    }

    private var isAuthenticated: Bool { libssh2_userauth_authenticated(handle) != 0 }

    /// Fehlercodes, nach denen die Verbindung nicht mehr nutzbar ist – im Gegensatz zu einer abgelehnten Anmeldung.
    static func isConnectionLost(_ code: Int32) -> Bool {
        [LIBSSH2_ERROR_SOCKET_DISCONNECT, LIBSSH2_ERROR_SOCKET_RECV, LIBSSH2_ERROR_SOCKET_SEND].contains(code)
    }

    private func authenticate(_ settings: SSHSettings, tryPublicKeys: Bool, carried: PasswordEntry?) throws {
        let user = settings.user
        guard let list = libssh2_userauth_list(handle, user, UInt32(user.utf8.count)) else {
            if isAuthenticated { return }
            throw lastError(localized("Anmeldung"))
        }
        let methods = String(cString: list).split(separator: ",").map(String.init)
        let triedKeys = tryPublicKeys && methods.contains("publickey")
        if triedKeys {
            authenticateWithAgent(settings)
            if isAuthenticated { return }
            for file in settings.identityFiles where !file.hasSuffix(".pub") && FileManager.default.fileExists(atPath: file) {
                try authenticateWithKeyFile(file, user: user)
                if isAuthenticated { return }
            }
        }
        if methods.contains("password") {
            var entry = carried
            do {
                if try authenticateWithPassword(settings, entry: &entry) { return }
            } catch is ConnectionLost {
                // libssh2 bemerkt die Trennung erst beim nächsten Paket, also beim Passwort.
                if triedKeys { throw PublicKeyAttemptsExhausted(entry: entry) }
                throw FileError(lastError(localized("Anmeldung")).message)
            }
        } else if methods.contains("keyboard-interactive") {
            try authenticateInteractively(settings)
            if isAuthenticated { return }
        }
        throw FileError(localized("Anmeldung an %@ als %@ fehlgeschlagen", settings.hostName as NSString, user as NSString))
    }

    /// Erst das gespeicherte, dann das mitgebrachte, dann bis zu drei eingegebene Passwörter.
    /// `entry` hält das zuletzt eingegebene Passwort, falls die Verbindung dabei abreißt.
    private func authenticateWithPassword(_ settings: SSHSettings, entry: inout PasswordEntry?) throws -> Bool {
        let user = settings.user
        let account = "\(user)@\(settings.hostName):\(settings.port)"
        if let saved = interaction.storedPassword(for: account) {
            if try login(user, password: saved) { return true }
            interaction.deletePassword(for: account)
        }
        if let given = entry, try login(user, password: given.password) {
            if given.remember { interaction.savePassword(given.password, for: account) }
            return true
        }
        for _ in 0..<3 {
            guard let typed = interaction.requestPassword(localized("Passwort für %@:", "\(user)@\(settings.hostName)" as NSString), account: account) else { throw OperationAborted() }
            entry = typed
            guard try login(user, password: typed.password) else { continue }
            if typed.remember { interaction.savePassword(typed.password, for: account) }
            return true
        }
        return false
    }

    /// `true` bei Erfolg, `false` bei falschem Passwort. Andere Fehler werden geworfen, damit nicht
    /// auf einer toten Verbindung erneut nach dem Passwort gefragt wird.
    private func login(_ user: String, password: String) throws -> Bool {
        let code = libssh2_userauth_password_ex(handle, user, UInt32(user.utf8.count), password, UInt32(password.utf8.count), nil)
        switch code {
        case 0: return true
        case LIBSSH2_ERROR_AUTHENTICATION_FAILED: return false
        case LIBSSH2_ERROR_PASSWORD_EXPIRED: throw FileError(localized("Das Passwort ist abgelaufen und muss auf dem Server geändert werden"))
        case _ where Self.isConnectionLost(code): throw ConnectionLost()
        default: throw lastError(localized("Anmeldung"))
        }
    }

    /// Öffentliche Schlüssel der IdentityFile-Einträge: aus der `.pub`-Datei (sie selbst oder daneben), sonst aus
    /// dem privaten Schlüssel im OpenSSH-Format. `nil`, wenn sich ein vorhandener Schlüssel nicht lesen lässt.
    static func publicKeyBlobs(_ files: [String]) -> [Data]? {
        var blobs: [Data] = []
        for file in files {
            if let blob = publicKeyBlob(file) {
                blobs.append(blob)
            } else if FileManager.default.fileExists(atPath: file) {
                return nil
            }
        }
        return blobs
    }

    private static func publicKeyBlob(_ file: String) -> Data? {
        let path = file.hasSuffix(".pub") ? file : file + ".pub"
        if let text = try? String(contentsOfFile: path, encoding: .utf8) {
            let fields = text.split(whereSeparator: \.isWhitespace)
            return fields.count >= 2 ? Data(base64Encoded: String(fields[1])) : nil
        }
        guard let text = try? String(contentsOfFile: file, encoding: .utf8) else { return nil }
        let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        guard let begin = lines.firstIndex(of: "-----BEGIN OPENSSH PRIVATE KEY-----"),
              let end = lines.firstIndex(of: "-----END OPENSSH PRIVATE KEY-----"), begin < end,
              let data = Data(base64Encoded: lines[(begin + 1)..<end].joined()) else { return nil }
        let magic = Data("openssh-key-v1\0".utf8)
        guard data.starts(with: magic) else { return nil }
        var offset = magic.count
        func length() -> Int? {
            guard offset + 4 <= data.count else { return nil }
            let value = data[offset..<offset + 4].reduce(0) { $0 << 8 | Int($1) }
            offset += 4
            return value
        }
        func field() -> Data? {
            guard let count = length(), offset + count <= data.count else { return nil }
            offset += count
            return data.subdata(in: offset - count..<offset)
        }
        guard field() != nil, field() != nil, field() != nil, let keys = length(), keys >= 1 else { return nil }
        return field()
    }

    /// Mit `IdentitiesOnly` nur die Agent-Schlüssel, die als IdentityFile eingetragen sind – wie OpenSSH.
    private func authenticateWithAgent(_ settings: SSHSettings) {
        let allowed: [Data]? = settings.identitiesOnly ? Self.publicKeyBlobs(settings.identityFiles) : nil
        if allowed?.isEmpty == true { return }
        guard let agent = libssh2_agent_init(handle) else { return }
        defer {
            libssh2_agent_disconnect(agent)
            libssh2_agent_free(agent)
        }
        if let path = settings.identityAgent { libssh2_agent_set_identity_path(agent, path) }
        guard libssh2_agent_connect(agent) == 0, libssh2_agent_list_identities(agent) == 0 else { return }
        var previous: UnsafeMutablePointer<libssh2_agent_publickey>?
        var identity: UnsafeMutablePointer<libssh2_agent_publickey>?
        var offered = Set<Data>()
        while libssh2_agent_get_identity(agent, &identity, previous) == 0, let current = identity {
            previous = current
            // Doppelte Schlüssel (z. B. zweimal in 1Password) nur einmal anbieten; jeder Versuch zählt gegen MaxAuthTries.
            let blob = Data(bytes: current.pointee.blob, count: current.pointee.blob_len)
            guard offered.insert(blob).inserted, allowed?.contains(blob) != false else { continue }
            if libssh2_agent_userauth(agent, settings.user, current) == 0 { return }
        }
    }

    private func authenticateWithKeyFile(_ file: String, user: String) throws {
        guard libssh2_userauth_publickey_fromfile_ex(handle, user, UInt32(user.utf8.count), nil, file, nil) == LIBSSH2_ERROR_FILE else { return }
        guard let passphrase = interaction.requestSecret(localized("Passphrase für %@:", PosixPath.name(file) as NSString)) else { throw OperationAborted() }
        _ = libssh2_userauth_publickey_fromfile_ex(handle, user, UInt32(user.utf8.count), nil, file, passphrase)
    }

    private func authenticateInteractively(_ settings: SSHSettings) throws {
        let context = KeyboardInteractiveContext(interaction: interaction, label: "\(settings.user)@\(settings.hostName)")
        let pointer = Unmanaged.passRetained(context)
        defer { pointer.release() }
        libssh2_session_abstract(handle).pointee = pointer.toOpaque()
        _ = libssh2_userauth_keyboard_interactive_ex(handle, settings.user, UInt32(settings.user.utf8.count)) { _, _, _, _, count, prompts, responses, abstract in
            guard let abstract, let prompts, let responses, let context = abstract.pointee else { return }
            let interactive = Unmanaged<KeyboardInteractiveContext>.fromOpaque(context).takeUnretainedValue()
            for index in 0..<Int(count) {
                let prompt = prompts[index]
                let text = prompt.text.map { String(decoding: UnsafeBufferPointer(start: $0, count: Int(prompt.length)), as: UTF8.self) } ?? ""
                let entered = interactive.interaction.requestSecret("\(interactive.label): \(text)")
                if entered == nil { interactive.cancelled = true }
                let answer = entered ?? ""
                responses[index] = LIBSSH2_USERAUTH_KBDINT_RESPONSE(text: strdup(answer), length: UInt32(answer.utf8.count))
            }
        }
        if context.cancelled { throw OperationAborted() }
    }
}

private final class KeyboardInteractiveContext {
    let interaction: SSHInteraction
    let label: String
    var cancelled = false

    init(interaction: SSHInteraction, label: String) {
        self.interaction = interaction
        self.label = label
    }
}
