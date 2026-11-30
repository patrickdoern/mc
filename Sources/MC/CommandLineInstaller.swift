import AppKit
import MCCore

final class CommandLineInstaller: NSObject {
    static let shared = CommandLineInstaller()

    @objc func install() {
        let title = localized("Befehle mc und mcedit")
        guard let resources = Bundle.main.resourcePath, FileManager.default.fileExists(atPath: resources + "/bin/mc") else {
            Dialogs.info(title: title, message: localized("Die Befehle sind nur in der gebündelten App enthalten (Entwicklungsbuild)."))
            return
        }
        let tools = CommandLineTools(scripts: resources + "/bin", appPath: Bundle.main.bundlePath)
        guard Dialogs.confirm(title: title, message: localized("mc und mcedit nach ~/.local/bin installieren? Vorhandene Befehle von Moonlight Commander werden ersetzt."), confirm: localized("Installieren")) else { return }
        let outcome: CommandLineTools.Outcome
        do {
            outcome = try tools.install()
        } catch {
            Dialogs.show(error: error)
            return
        }
        var message = localized("Installiert: %@", outcome.installed.joined(separator: ", ") as NSString)
        if outcome.skipped.contains("mcedit") {
            message += "\n" + localized("~/.local/bin/mcedit gehört zu einem anderen Editor und bleibt unverändert.")
        }
        guard !tools.isOnPath else {
            Dialogs.info(title: title, message: message)
            return
        }
        guard (ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh").hasSuffix("/zsh") else {
            Dialogs.info(title: title, message: message + "\n\n" + localized("~/.local/bin steht noch nicht im PATH. Bitte in der Konfiguration der Shell ergänzen:") + "\n" + #"export PATH="$HOME/.local/bin:$PATH""#)
            return
        }
        guard Dialogs.confirm(title: title, message: message + "\n\n" + localized("~/.local/bin steht noch nicht im PATH. Eintrag in ~/.zshrc ergänzen?"), confirm: localized("Ergänzen"), cancel: localized("Nein")) else { return }
        do {
            try tools.addToPath()
            Dialogs.info(title: title, message: localized("~/.zshrc ergänzt. Die Befehle stehen in neuen Terminalfenstern bereit."))
        } catch {
            Dialogs.show(error: error)
        }
    }
}
