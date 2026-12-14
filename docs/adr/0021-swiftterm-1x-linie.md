# ADR-0021: Das Terminal nutzt SwiftTerm aus der 1.x-Linie, exakt gepinnt

- Status: Accepted
- Datum: 2026-12-14

Ersetzt ADR-0005.

## Kontext

SwiftTerm 1.5.1 ist von Schwachstellen betroffen, die sich über Terminal-Ausgaben auslösen lassen (GHSA-5f3c-w4m7-9mfw und weitere), behoben in 1.21.0 und 1.99.5. Das Hindernis aus ADR-0005 besteht in 1.21.0 nicht mehr: `swift-subprocess` ist dort keine Abhängigkeit. SwiftTerm 1.99.3 stürzte beim Öffnen des Terminals mit Stack Overflow ab; 1.99.5 und neuer sind nicht geprüft.

## Entscheidung

Das eingebettete Terminal nutzt SwiftTerm (MIT) mit `LocalProcessTerminalView`, exakt auf eine Version der 1.x-Linie gepinnt (derzeit 1.21.0). Ein Wechsel auf 1.99.x oder neuer wird nur gezielt angegangen und vorher im Terminal von Hand geprüft.

## Konsequenzen

Zum Bauen wird die Metal-Toolchain von Xcode gebraucht (`xcodebuild -downloadComponent MetalToolchain`), weil SwiftTerm einen Metal-Shader mitbringt. Die App nutzt den Metal-Renderer nicht; das Ressourcenpaket muss nicht ins App-Bundle. Build und Tests decken das Terminal nicht ab, jedes Update braucht einen Test von Hand.

## Verworfene Alternativen

Bei 1.5.1 bleiben (Schwachstellen offen). 1.99.x (Absturz bei 1.99.3). `--build-system native`, um ohne Metal-Toolchain zu bauen (von SwiftPM abgekündigt, erzeugt eine Warnung).

## Geltungsbereich und Ausnahmen

Das gesamte Terminal-Feature.
