import Foundation

final class Bsdtar {
    private static let executable = "/usr/bin/bsdtar"
    private static let errorLimit = 4096

    let output: FileHandle?
    private(set) var pid: pid_t = 0
    private var status: Int32?
    private let errorsDone = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var errors = Data()
    private var asksForPassphrase = false
    private let passphrase: String?
    private var passphrasePrompts = 0

    /// Startet bsdtar in einer eigenen Sitzung ohne Terminal. Mit `passphrase` liest es das Kennwort daher
    /// immer von stdin – es steht nicht in der Prozessliste und hängt nicht an einem Terminal, falls der mc
    /// aus einem gestartet wurde. Fragt bsdtar ein zweites Mal, wurde es nicht angenommen.
    init(_ arguments: [String], capturesOutput: Bool, passphrase: String? = nil) throws {
        self.passphrase = passphrase
        let input = passphrase.map { _ in Pipe() }
        let pipe = capturesOutput ? Pipe() : nil
        output = pipe?.fileHandleForReading
        let errorPipe = Pipe()
        if let input, let passphrase {
            // Vor dem Start in den Puffer schreiben: Endet bsdtar früh, gibt es so kein SIGPIPE.
            input.fileHandleForWriting.write(Data((passphrase + "\n").utf8))
            try? input.fileHandleForWriting.close()
        }
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        if let input { posix_spawn_file_actions_adddup2(&actions, input.fileHandleForReading.fileDescriptor, 0) } else { posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0) }
        if let pipe { posix_spawn_file_actions_adddup2(&actions, pipe.fileHandleForWriting.fileDescriptor, 1) } else { posix_spawn_file_actions_addopen(&actions, 1, "/dev/null", O_WRONLY, 0) }
        posix_spawn_file_actions_adddup2(&actions, errorPipe.fileHandleForWriting.fileDescriptor, 2)
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))
        var defaults = sigset_t()
        sigfillset(&defaults)
        posix_spawnattr_setsigdefault(&attributes, &defaults)
        var unblocked = sigset_t()
        sigemptyset(&unblocked)
        posix_spawnattr_setsigmask(&attributes, &unblocked)
        // Wie Foundation.Process: Argumente in Dateisystem-Darstellung, damit Pfade im Archiv gleich gefunden werden.
        let argv = ([Self.executable] + arguments).map { strdup(($0 as NSString).fileSystemRepresentation) } + [nil]
        let environment = ProcessInfo.processInfo.environment.merging(["LC_ALL": "C"]) { $1 }
        let envp = environment.map { strdup($0.key + "=" + $0.value) } + [nil]
        defer { (argv + envp).forEach { free($0) } }
        let code = posix_spawn(&pid, Self.executable, &actions, &attributes, argv, envp)
        try? input?.fileHandleForReading.close()
        try? pipe?.fileHandleForWriting.close()
        try? errorPipe.fileHandleForWriting.close()
        guard code == 0 else { throw FileError(path: Self.executable, errno: code) }
        // stderr blockierend lesen, bis bsdtar es schließt; readabilityHandler meldet das Ende hier nicht zuverlässig.
        let errors = errorPipe.fileHandleForReading
        DispatchQueue.global(qos: .utility).async { [weak self] in
            var buffer = [UInt8](repeating: 0, count: 4096)
            while true {
                let count = read(errors.fileDescriptor, &buffer, buffer.count)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { break }
                self?.received(Data(buffer[0..<count]))
            }
            try? errors.close()
            self?.errorsDone.signal()
        }
    }

    deinit {
        guard pid > 0, status == nil else { return }
        kill(pid, SIGTERM)
        _ = reap(blocking: true)
    }

    var isRunning: Bool { lock.withLock { reap(blocking: false) == nil } }

    func terminate() {
        if isRunning { kill(pid, SIGTERM) }
    }

    /// Exit-Status, sobald bsdtar beendet ist; nur unter `lock` aufrufen.
    private func reap(blocking: Bool) -> Int32? {
        if let status { return status }
        var value: Int32 = 0
        while true {
            let result = waitpid(pid, &value, blocking ? 0 : WNOHANG)
            if result == pid { status = value; return value }
            if result == -1 && errno == EINTR { continue }
            return result == 0 ? nil : -1
        }
    }

    func failure() -> String? {
        var status: Int32 = -1
        while true {
            // Nicht unter `lock` blockieren: `received` braucht ihn, während bsdtar noch schreibt.
            var value: Int32 = 0
            let result = waitpid(pid, &value, 0)
            if result == pid { status = value; break }
            if result == -1 && errno == EINTR { continue }
            status = lock.withLock { self.status ?? -1 }
            break
        }
        lock.withLock { if self.status == nil { self.status = status } }
        _ = errorsDone.wait(timeout: .now() + 1)
        return lock.withLock {
            if asksForPassphrase { return passphrase == nil ? localized("verschlüsselte Archive werden nicht unterstützt") : localized("Kennwort wurde nicht angenommen") }
            // Normal beendet mit Exit-Code 0: unteres Byte 0 (kein Signal), Exit-Code im zweiten Byte.
            guard (status & 0x7f) != 0 || (status >> 8) & 0xff != 0 else { return nil }
            return String(decoding: errors, as: UTF8.self).split(separator: "\n").first.map(String.init) ?? ""
        }
    }

    private func received(_ data: Data) {
        let encrypted: Bool = lock.withLock {
            if passphrase != nil {
                // Die erste Abfrage beantwortet stdin; die Eingabeaufforderung gehört nicht in die Fehlermeldung.
                let text = String(decoding: data, as: UTF8.self)
                passphrasePrompts += text.components(separatedBy: "Enter passphrase:").count - 1
                if errors.count < Self.errorLimit { errors.append(Data(text.replacingOccurrences(of: "Enter passphrase:", with: "").utf8)) }
                guard !asksForPassphrase, passphrasePrompts > 1 else { return false }
                asksForPassphrase = true
                return true
            }
            if errors.count < Self.errorLimit { errors.append(data) }
            guard !asksForPassphrase, String(decoding: errors, as: UTF8.self).lowercased().contains("passphrase") else { return false }
            asksForPassphrase = true
            return true
        }
        if encrypted { terminate() }
    }
}
