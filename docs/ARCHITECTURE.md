# Architektur (Stand 2026-10-26)

MacRemote steuert einen Mac vom iPad/iPhone – im WLAN und von unterwegs, ohne eigenen Server. Entscheidungen mit Begründung: `DECISIONS.md`.

## Überblick
```
iPad/iPhone (RemoteClient)                         Mac (MacHost, Menüleiste)
┌──────────────────────────┐   Signaling           ┌──────────────────────────┐
│ HostListView             │ ─ WLAN: Bonjour/TCP ─ │ BonjourHostListener      │
│ SessionController        │ ─ unterwegs: Relay ── │ RelayMailbox (Public DB) │
│  PeerSession (client)    │                       │ HostController           │
│   ├ Video  ◄──────────── WebRTC (DTLS-SRTP, P2P) ──────────  ScreenCapturer │
│   ├ "control" ◄────────► ControlMessage (JSON) ◄────────►  InputInjector  │
│   └ "files"   ◄────────► Dateien, Bild-Zwischenablage ◄──►  ClipboardSync  │
└──────────────────────────┘                       └──────────────────────────┘
```

## Pakete und Ordner
- **`Packages/MacRemoteKit`** (iOS + macOS)
  - `Protocol/` – `ControlMessage` (Eingaben, Displays, Zwischenablage, Hinweise), `MacKeyCode` (HID → macOS-Keycodes)
  - `Signaling/` – `SignalMessage`, `SignalingChannel`-Protokoll, `SecureConnection` (TCP, längenpräfixiert, verschlüsselt + gegenseitig authentifiziert per `LANHandshake`, D20), Bonjour-Listener/-Browser (TXT `id` = Geräte-ID, nur zur Zuordnung)
  - `Relay/` – `RelayMailbox` + `RelaySignalingChannel` (Public CloudKit DB, nur Zugriff per Record-ID), `RelayCrypto` (Curve25519, HKDF, ChaChaPoly, Vergleichszahl), `TOTP`/`TOTPGuard`, `SessionTokens`, `PeerStore` (Schlüsselbund), `PairingCode`
  - `Transport/` – `PeerSession` (WebRTC, Kanäle „control“ und „files“, Stats, Kandidaten-Bündelung), `FileTransferManager`, `FileNames`
  - `Log`, `DeviceIdentity`
- **`MacHost/`** – `HostController` (Sitzungen, Autorisierung, Kopplung), `ScreenCapturer` (ScreenCaptureKit, nativ bis 3840 px), `InputInjector` (CGEvent), `ClipboardSync`, `WelcomeWindow`, `SettingsView`, `AuthenticatorSetupView`
- **`RemoteClient/`** – `HostBrowser`/`HostListView` (WLAN + gekoppelte Macs), `SessionController`, `SessionView`, `InputSurfaceView` (Gesten, Tastatur), `GestureHelpView`

## Verbindungsaufbau
1. **WLAN**: Bonjour findet den Mac, verschlüsseltes TCP-Signaling (D20), Trickle-ICE. Ungekoppelt → Code + Zahlenvergleich auf beiden Geräten (D14, D20), danach gekoppelt.
2. **Unterwegs**: gekoppelter Mac wird über seinen `host-<MacID>`-Record gefunden (Präsenz, 60-s-Heartbeat, beim Beenden sofort offline). Signaling über verschlüsselte, nummerierte Kanäle in der Public DB, Kandidaten gebündelt (D11). Autorisierung per Authenticator-Code oder Sitzungs-Token (D13).
3. WebRTC baut die direkte Verbindung (STUN). TURN-Relay für VPN/Firmennetze fehlt noch (M3).

## Wer darf was (Host)
Ungekoppelte Geräte bekommen nie eine Sitzung. Wer ein Gerät ist, beweist sein Schlüssel (WLAN-Handshake bzw. Relay-Verschlüsselung), nicht die Geräte-ID (D20).

| Weg | ohne Code | mit Authenticator-Code | Sitzungs-Token |
|---|---|---|---|
| WLAN / iCloud (gekoppelt) | nur wenn „Code bei jeder Verbindung“ aus | erlaubt, Token für 12 h | erlaubt |
| Koppeln (WLAN / iCloud) | nie | plus Zahlenvergleich am Mac (im WLAN auch am iPad) | – |

## Energiesparen (D18)
- Das iPad wählt ein Bildprofil (`EnergyMode`: Automatisch / Beste Qualität / Energiesparen) und schickt dem Mac `ControlMessage.videoLimits` (fps, längste Kante in px, kbps, Pause).
- `EnergyPolicy.decide` (Kit, getestet) entscheidet bei „Automatisch“: Stromsparmodus → Wärme (≥ serious) → Akku ≤ 20 % ohne Ladekabel → Mobilfunk/Hotspot/Datensparmodus → sonst voll. Gerätezustand liefert `DeviceConditionsMonitor` (nur während einer Sitzung).
- Der Mac begrenzt die Werte (`clamped()`), setzt Bitrate/fps/Pause am Encoder (`PeerSession.setVideoLimits`) und Größe/fps an der Quelle (`SCStream.updateConfiguration`, alle Aufnahme-Änderungen seriell).
- Hintergrund: Video pausiert, `RTCMTLVideoView` zeichnet nicht. Gesendet wird nur bei Änderung; nach jedem (Re-)Connect neu.

## Lokalisierung (D23)
Stub, wird in T12 vervollständigt. Quellsprache Englisch, Übersetzungen de/es in `*.xcstrings` (`MacHost/`, `RemoteClient/`, Kit unter `Resources/`).
- Prüfung: `cd Packages/MacRemoteKit && swift test` (Target `LocalizationTests`: Vollständigkeit, Platzhalter, keine deutschen Literale außerhalb der Ausnahmeliste in `CatalogTests.swift`).
- Sync neuer Code-Strings in die Kataloge: `tools/sync-localizations.sh` (`xcodebuild -exportLocalizations -project MacRemote.xcodeproj -localizationPath build/loc -exportLanguage de -exportLanguage es`). Der Export schreibt die Quell-Kataloge in-place um (neue Schlüssel ohne Übersetzung, `CFBundleDisplayName`/`CFBundleName` als `new` in `InfoPlist.xcstrings`); `xcodebuild build` tut das nicht. Danach Diff prüfen, übersetzen, `swift test`.

## Bauen und Testen
Siehe `CLAUDE.md`. Wichtigster automatischer Test: `FileTransferTests` – zwei echte WebRTC-Sitzungen im Testprozess.
