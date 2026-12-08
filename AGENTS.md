# MacRemote – Arbeitsanweisung

TeamViewer-ähnliche Fernsteuerung: macOS-Host (Menüleisten-App) + iOS/iPadOS-Client, über WebRTC.

## Autonomes Arbeiten – Ablauf pro Sitzung
1. Lies `docs/GOALS.md` (wohin), `docs/CURRENT_TASK.md` (woran gerade), `docs/NEXT_STEPS.md` (was danach).
2. Arbeite den aktuellen Task ab. Keine Rückfragen für Dinge, die in `docs/DECISIONS.md` entschieden sind.
3. Nach jedem abgeschlossenen Schritt:
   - `docs/WORKLOG.md` oben einen Eintrag ergänzen (Datum, was, Ergebnis, offene Punkte).
   - `docs/CURRENT_TASK.md` Checkliste abhaken.
4. Task fertig → nächsten Eintrag aus `NEXT_STEPS.md` nach `CURRENT_TASK.md` ziehen.
5. Neue Architekturentscheidung → `docs/DECISIONS.md` (kurz: Entscheidung, Grund, Alternativen).
6. Blockiert (Apple-Account, Hardware, Rechte-Dialoge, Kosten) → in `CURRENT_TASK.md` unter „Blocker“ eintragen und mit dem nächsten unblockierten Schritt weitermachen.

## Bauen & Testen
```bash
xcodegen generate                       # Projekt aus project.yml erzeugen (.xcodeproj ist nicht eingecheckt)
cd Packages/MacRemoteKit && swift test  # Protokoll-Tests
xcodebuild -project MacRemote.xcodeproj -scheme MacHost -configuration Debug -derivedDataPath build build
xcodebuild -project MacRemote.xcodeproj -scheme RemoteClient -destination 'platform=iOS Simulator,name=iPad Pro 13-inch (M5)' -derivedDataPath build build
```

## Struktur
- `Packages/MacRemoteKit` – gemeinsam: Protokoll (`ControlMessage`, `MacKeyCode`), Signaling (`SignalingChannel`, Bonjour), Transport (`PeerSession`, WebRTC)
- `MacHost/` – ScreenCaptureKit-Capture, CGEvent-Input, Freigabe-Dialog
- `RemoteClient/` – SwiftUI, Video (RTCMTLVideoView), Touch-/Tastatur-Eingabe

## Test-Hinweise
- Host neu starten: `osascript -e 'tell application id "com.felixbaumann.macremote.host.dev" to quit'` (nicht `pkill`, sonst keine Offline-Meldung), dann `open build/Build/Products/Debug/MacRemote\ Host\ Dev.app`.
- Logs: `/usr/bin/log show --last 2m --info --predicate 'subsystem == "com.felixbaumann.macremote"'` (Mac) bzw. `xcrun simctl spawn <UDID> log show …` (Simulator).
- Der Simulator spiegelt die Mac-Zwischenablage selbst – Clipboard-Tests nur über die Logzeilen „Clipboard: …“ bewerten.
- Vor Tests, die die Mac-Zwischenablage ändern, sie mit einem Skript sichern und danach wiederherstellen.

## Konventionen
- Swift 5 Sprachmodus, Code/Kommentare englisch.
- UI-Texte englisch im Code, Übersetzungen (de, es) in `*.xcstrings` (D23); deutsche Texte nur im Katalog. Logs englisch, nicht lokalisiert. Docs bleiben deutsch.
- Callbacks aus Kit kommen auf dem Main-Queue; Controller sind `@MainActor`.
- Neue Signaling-Wege implementieren `SignalingChannel` – `PeerSession` bleibt unverändert.
