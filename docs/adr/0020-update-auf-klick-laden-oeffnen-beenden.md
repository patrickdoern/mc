# ADR-0020: Die App greift nur mit Zustimmung ins Netz; ein Update lädt sie nur auf ausdrücklichen Klick, öffnet die DMG und beendet sich

- Status: Accepted
- Datum: 2026-11-30

## Kontext

ADR-0011 erlaubte bei einer neueren Version nur einen Hinweis mit Link zur Download-Seite. Um die App aus der DMG zu ersetzen, muss sie beendet sein; der Inhaber musste dafür nach dem Download jedes Mal selbst Moonlight Commander schließen und wollte das in einem Schritt. Ersetzt ADR-0011.

## Entscheidung

- Die Update-Prüfung bleibt wie in ADR-0011: automatisch nur nach Zustimmung beim ersten Start, höchstens einmal je 24 Stunden, Abfrage von `https://api.github.com/repos/patrickdoern/mc/releases/latest` ohne persönliche Daten; „Nach Updates suchen …“ prüft jederzeit.
- Enthält das Release ein `.dmg`-Asset mit HTTPS-Adresse auf `github.com`, bietet der Hinweis „Aktualisieren“, „Download-Seite“ und „Später“ an. Ohne solches Asset bleibt es beim Link zur Download-Seite.
- Nur nach Klick auf „Aktualisieren“ lädt die App die DMG mit Fortschrittsanzeige (abbrechbar) als `Moonlight Commander <Version>.dmg` nach `~/Downloads`, ersetzt dabei eine gleichnamige Datei, öffnet die DMG und beendet sich über den normalen Beenden-Weg (Nachfrage bei ungespeicherten Editoren bleibt).
- Die App ersetzt sich nicht selbst; das Ziehen nach „Applications“ bleibt Schritt des Nutzers.

## Konsequenzen

Ein Update braucht einen Klick und das Ziehen der App, kein manuelles Beenden mehr. Beim Download sieht GitHub zusätzlich IP-Adresse und User-Agent; die Datenschutzerklärung beschreibt das. Die Echtheit der DMG sichern Signatur und Notarisierung (ADR-0003), die App prüft sie nicht selbst. Der Asset-Name der DMG darf sich ändern, solange er auf `.dmg` endet.

## Verworfene Alternativen

- Sparkle oder ein eigenes Selbstersetzen: zusätzliche Abhängigkeit bzw. Installationslogik, wie schon in ADR-0011 verworfen.
- Nur den Download-Link im Browser öffnen und beenden: der Nutzer müsste die DMG selbst suchen und öffnen.

## Geltungsbereich und Ausnahmen

Update-Prüfung und Update-Download von Moonlight Commander. Moonlight Edit (eigenes Repository) ist nicht betroffen. Verbindungen zu Servern, die der Nutzer selbst öffnet, sind davon unabhängig.
