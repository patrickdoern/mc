import Foundation

public struct CommandLineTools {
    public static let names = ["mc", "mcedit"]
    static let marker = "moonlight-commander://"
    static let pathLine = "export PATH=\"$HOME/.local/bin:$PATH\""
    static let shellFiles = [".zshenv", ".zprofile", ".zshrc", ".zlogin"]

    public struct Outcome: Equatable {
        public let installed: [String]
        public let skipped: [String]
    }

    public let scripts: String
    public let appPath: String
    public let home: String

    public init(scripts: String, appPath: String, home: String = NSHomeDirectory()) {
        self.scripts = scripts
        self.appPath = appPath
        self.home = home
    }

    public var directory: String { PosixPath.join(home, ".local/bin") }

    public func install() throws -> Outcome {
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        var installed: [String] = []
        var skipped: [String] = []
        for name in Self.names {
            let target = PosixPath.join(directory, name)
            if let existing = try? String(contentsOfFile: target, encoding: .utf8), !existing.contains(Self.marker) {
                skipped.append(name)
                continue
            }
            let template = try String(contentsOfFile: PosixPath.join(scripts, name), encoding: .utf8)
            try Data(Self.script(template, appPath: appPath).utf8).write(to: URL(fileURLWithPath: target), options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: target)
            installed.append(name)
        }
        return Outcome(installed: installed, skipped: skipped)
    }

    public var isOnPath: Bool {
        if (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").contains(where: { String($0) == directory }) { return true }
        return Self.shellFiles.contains { file in
            (try? String(contentsOfFile: PosixPath.join(home, file), encoding: .utf8))?.contains(".local/bin") == true
        }
    }

    public var shellFile: String { PosixPath.join(home, ".zshrc") }

    public func addToPath() throws {
        let existing = (try? String(contentsOfFile: shellFile, encoding: .utf8)) ?? ""
        let separator = existing.isEmpty || existing.hasSuffix("\n") ? "" : "\n"
        if !FileManager.default.fileExists(atPath: shellFile) {
            FileManager.default.createFile(atPath: shellFile, contents: nil)
        }
        let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: shellFile))
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data((separator + Self.pathLine + "\n").utf8))
    }

    static func script(_ template: String, appPath: String) -> String {
        let quoted = "'" + appPath.replacingOccurrences(of: "'", with: "'\\''") + "'"
        return template.split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.hasPrefix("app=") ? "app=" + quoted : String($0) }
            .joined(separator: "\n")
    }
}
