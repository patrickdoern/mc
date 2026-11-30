import Foundation
import Testing
@testable import MCCore

@Suite struct CommandLineToolsTests {
    private let root = NSTemporaryDirectory() + "mc-tests-" + UUID().uuidString
    private var scripts: String { root + "/scripts" }
    private var home: String { root + "/home" }

    private func tools(appPath: String = "/Applications/Moonlight Commander.app") throws -> CommandLineTools {
        try FileManager.default.createDirectory(atPath: scripts, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
        for name in CommandLineTools.names {
            try "#!/bin/zsh\napp=\"/Applications/Moonlight Commander.app\"\nexec open \"moonlight-commander://\(name)\"\n".write(toFile: scripts + "/" + name, atomically: true, encoding: .utf8)
        }
        return CommandLineTools(scripts: scripts, appPath: appPath, home: home)
    }

    @Test func installsExecutableScriptsWithActualAppPath() throws {
        let tools = try tools(appPath: "/Users/me/Apps/It's Moonlight Commander.app")
        #expect(try tools.install() == .init(installed: ["mc", "mcedit"], skipped: []))
        let mc = try String(contentsOfFile: home + "/.local/bin/mc", encoding: .utf8)
        #expect(mc == "#!/bin/zsh\napp='/Users/me/Apps/It'\\''s Moonlight Commander.app'\nexec open \"moonlight-commander://mc\"\n")
        let attributes = try FileManager.default.attributesOfItem(atPath: home + "/.local/bin/mcedit")
        #expect((attributes[.posixPermissions] as? Int) == 0o755)
    }

    @Test func keepsForeignMceditButReplacesOwnScripts() throws {
        let tools = try tools()
        try FileManager.default.createDirectory(atPath: tools.directory, withIntermediateDirectories: true)
        try "exec open \"moonlight-edit://edit\"\n".write(toFile: tools.directory + "/mcedit", atomically: true, encoding: .utf8)
        try "old moonlight-commander://open\n".write(toFile: tools.directory + "/mc", atomically: true, encoding: .utf8)
        #expect(try tools.install() == .init(installed: ["mc"], skipped: ["mcedit"]))
        #expect(try String(contentsOfFile: tools.directory + "/mcedit", encoding: .utf8) == "exec open \"moonlight-edit://edit\"\n")
    }

    @Test func detectsAndAddsPathEntry() throws {
        let tools = try tools()
        try "alias ll='ls -l'".write(toFile: home + "/.zshrc", atomically: true, encoding: .utf8)
        #expect(!tools.isOnPath)
        try tools.addToPath()
        #expect(tools.isOnPath)
        #expect(try String(contentsOfFile: home + "/.zshrc", encoding: .utf8) == "alias ll='ls -l'\nexport PATH=\"$HOME/.local/bin:$PATH\"\n")
    }

    @Test func createsShellFileWhenMissing() throws {
        let tools = try tools()
        try tools.addToPath()
        #expect(try String(contentsOfFile: home + "/.zshrc", encoding: .utf8) == "export PATH=\"$HOME/.local/bin:$PATH\"\n")
    }
}
