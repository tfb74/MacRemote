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
  - `Signaling/` – `SignalMessage`, `SignalingChannel`-Protokoll, `FramedConnection` (TCP, längenpräfixiert), Bonjour-Listener/-Browser (TXT `id` = Geräte-ID)
  - `Relay/` – `RelayMailbox` + `RelaySignalingChannel` (Public CloudKit DB, nur Zugriff per Record-ID), `RelayCrypto` (Curve25519, HKDF, ChaChaPoly, Vergleichszahl), `TOTP`/`TOTPGuard`, `SessionTokens`, `PeerStore` (Schlüsselbund), `PairingCode`
  - `Transport/` – `PeerSession` (WebRTC, Kanäle „control“ und „files“, Stats, Kandidaten-Bündelung), `FileTransferManager`, `FileNames`
  - `Log`, `DeviceIdentity`
- **`MacHost/`** – `HostController` (Sitzungen, Autorisierung, Kopplung), `ScreenCapturer` (ScreenCaptureKit, nativ bis 3840 px), `InputInjector` (CGEvent), `ClipboardSync`, `WelcomeWindow`, `SettingsView`, `AuthenticatorSetupView`
- **`RemoteClient/`** – `HostBrowser`/`HostListView` (WLAN + gekoppelte Macs), `SessionController`, `SessionView`, `InputSurfaceView` (Gesten, Tastatur), `GestureHelpView`

## Verbindungsaufbau
1. **WLAN**: Bonjour findet den Mac, TCP-Signaling, Trickle-ICE. Ungekoppelt → Zahlenvergleich (D14), danach gekoppelt.
2. **Unterwegs**: gekoppelter Mac wird über seinen `host-<MacID>`-Record gefunden (Präsenz, 60-s-Heartbeat, beim Beenden sofort offline). Signaling über verschlüsselte, nummerierte Kanäle in der Public DB, Kandidaten gebündelt (D11). Autorisierung per Authenticator-Code oder Sitzungs-Token (D13).
3. WebRTC baut die direkte Verbindung (STUN). TURN-Relay für VPN/Firmennetze fehlt noch (M3).

## Wer darf was (Host)
| Weg | ohne Code | mit Authenticator-Code | Sitzungs-Token |
|---|---|---|---|
| WLAN | vertrautes Gerät oder Dialog am Mac | erlaubt | – |
| iCloud | nur wenn „Code bei jeder Verbindung“ aus | erlaubt, Token für 12 h | erlaubt |
| Koppeln | Zahlenvergleich am Mac | erlaubt ohne Person am Mac | – |

## Bauen und Testen
Siehe `CLAUDE.md`. Wichtigster automatischer Test: `FileTransferTests` – zwei echte WebRTC-Sitzungen im Testprozess.
