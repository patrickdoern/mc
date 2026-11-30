import AppKit
import MCCore

final class UpdateNotifier: NSObject {
    static let shared = UpdateNotifier()

    private static let interval: TimeInterval = 24 * 60 * 60

    private var installedVersion: String? {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    }

    func checkOnLaunch() {
        guard let installed = installedVersion else { return }
        if Settings.updateCheck == .unasked {
            let allowed = Dialogs.confirm(
                title: localized("Nach Updates suchen"),
                message: localized("Beim Start nach neuen Versionen suchen?") + "\n\n" + localized("Dazu wird api.github.com kontaktiert. Es werden keine persönlichen Daten gesendet. Das lässt sich unter Konfiguration jederzeit ändern."),
                confirm: localized("Ja"),
                cancel: localized("Nein")
            )
            Settings.updateCheck = allowed ? .enabled : .disabled
        }
        guard Settings.updateCheck == .enabled else { return }
        if let last = Settings.lastUpdateCheck, Date().timeIntervalSince(last) < Self.interval { return }
        Settings.lastUpdateCheck = Date()
        Task { @MainActor in
            guard case .newer(let release)? = try? await UpdateCheck.check(installedVersion: installed),
                  Settings.shownUpdateVersion != release.tag
            else { return }
            Settings.shownUpdateVersion = release.tag
            offer(release, installed: installed)
        }
    }

    @objc func checkNow() {
        guard let installed = installedVersion else {
            Dialogs.info(title: localized("Nach Updates suchen"), message: localized("Version unbekannt (Entwicklungsbuild)"))
            return
        }
        Task { @MainActor in
            do {
                switch try await UpdateCheck.check(installedVersion: installed) {
                case .newer(let release): offer(release, installed: installed)
                case .upToDate: Dialogs.info(title: localized("Nach Updates suchen"), message: localized("Du hast die neueste Version."))
                }
            } catch {
                Dialogs.show(error: error)
            }
        }
    }

    private func offer(_ release: ReleaseInfo, installed: String) {
        let version = release.tag.hasPrefix("v") ? String(release.tag.dropFirst()) : release.tag
        let message = localized("Version %@ ist verfügbar (installiert: %@).", version as NSString, installed as NSString)
        guard let download = release.download else {
            if Dialogs.confirm(title: localized("Update verfügbar"), message: message, confirm: localized("Download-Seite"), cancel: localized("Später")) {
                NSWorkspace.shared.open(release.url)
            }
            return
        }
        let dialog = ClassicDialog(title: localized("Update verfügbar"), message: message + "\n\n" + localized("„Aktualisieren“ lädt das Update in den Ordner „Downloads“, öffnet es und beendet Moonlight Commander. Danach die App auf „Applications“ ziehen."))
        dialog.addButton(localized("Aktualisieren"), isDefault: true)
        dialog.addButton(localized("Download-Seite"))
        dialog.addButton(localized("Später"), isCancel: true)
        switch dialog.run() {
        case 0: update(from: download, version: version)
        case 1: NSWorkspace.shared.open(release.url)
        default: break
        }
    }

    private func update(from download: URL, version: String) {
        let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        let destination = downloads.appendingPathComponent("Moonlight Commander \(version).dmg")
        let dialog = ClassicDialog(title: localized("Update wird geladen"))
        dialog.addProgress()
        dialog.addButton(localized("Abbrechen"), isDefault: true, isCancel: true)
        var outcome: Result<Void, Error>?
        let task = URLSession.shared.downloadTask(with: download) { location, response, error in
            let result = Result {
                guard let location else { throw error ?? URLError(.unknown) }
                try UpdateCheck.storeDownload(at: location, response: response, as: destination)
            }
            RunLoop.main.perform(inModes: [.common]) {
                outcome = result
                dialog.interrupt()
            }
        }
        let observation = task.progress.observe(\.fractionCompleted) { [weak task] progress, _ in
            guard let task else { return }
            let detail = localized("%@ von %@", Formatting.exactSize(task.countOfBytesReceived) as NSString, Formatting.exactSize(max(task.countOfBytesExpectedToReceive, 0)) as NSString)
            RunLoop.main.perform(inModes: [.common]) { dialog.updateProgress(path: destination.lastPathComponent, fraction: progress.fractionCompleted, detail: detail) }
        }
        task.resume()
        _ = dialog.run()
        observation.invalidate()
        guard let outcome else {
            task.cancel()
            return
        }
        do {
            try outcome.get()
        } catch {
            Dialogs.show(error: FileError(localized("Download fehlgeschlagen: %@", error.localizedDescription as NSString)))
            return
        }
        NSWorkspace.shared.open(destination)
        NSApp.terminate(nil)
    }
}
