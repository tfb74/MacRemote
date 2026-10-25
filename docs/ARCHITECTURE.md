# MacRemote – Mac per iPad/iPhone fernsteuern

## Context
Ziel: eine TeamViewer-ähnliche Lösung, mit der man einen Mac vom iPad/iPhone aus steuert – auch außerhalb des WLANs (Mobilfunk, fremde Netze) und während der Mac in einem VPN hängt. Langfristig für App Store / Kunden. Wunsch: möglichst **kein eigener Server**. Erster Wurf: Bild + Maus/Tastatur, mehrere Monitore, Zwischenablage & Dateien. Projektordner `/Users/felix/Projects/MacRemote` ist leer; Xcode 27.1 / macOS 27.2 vorhanden.

## Kernentscheidung: "ohne Server" realistisch umgesetzt
Ganz ohne Infrastruktur geht es über NAT/Mobilfunk nicht – die Geräte müssen sich irgendwo "finden". Lösung ohne *eigenen* Server:

| Aufgabe | Lösung | Eigener Server? |
|---|---|---|
| Geräte finden / Verbindungsaufbau (Signaling) | **CloudKit** (Apples iCloud-DB) + Push via CloudKit-Subscriptions | Nein |
| NAT-Durchdringung, direkte P2P-Verbindung | **WebRTC/ICE** mit öffentlichen STUN-Servern | Nein |
| Fallback wenn P2P blockiert (Firmen-VPN, symmetrisches NAT) | **Managed TURN** (z. B. Cloudflare Realtime TURN, nutzungsbasiert), TURN over TLS auf Port 443 | Nein (gemieteter Dienst) |

VPN-Fall: Bei Split-Tunnel-VPN läuft P2P normal über das Heim-Interface. Bei Full-Tunnel-VPN wird UDP oft blockiert → TURN/TLS:443 sieht aus wie normales HTTPS und kommt durch (sofern die Firmen-Policy es zulässt).

Sicherheit: WebRTC verschlüsselt Ende-zu-Ende (DTLS-SRTP), TURN sieht nur verschlüsselte Pakete. DTLS-Fingerprints werden über CloudKit ausgetauscht. Phase 1: CloudKit **Private DB** → nur Geräte derselben Apple-ID sehen sich (kein eigenes Account-System nötig). Später für "fremden Mac supporten": Public DB + Geräte-ID/Einmal-PIN.

## Architektur
```
MacRemote/
  project.yml                 # XcodeGen-Projektdefinition (Projekt reproduzierbar erzeugen)
  Packages/MacRemoteKit/      # Swift Package, von beiden Apps genutzt
    Protocol/                 # Nachrichten: Input-Events, Display-Liste, Clipboard, File-Chunks (Codable, binär über DataChannel)
    Signaling/                # CloudKitSignaling: Offer/Answer/ICE als CKRecords, Subscriptions
    Transport/                # WebRTC-PeerConnection-Wrapper, DataChannels ("input", "control", "files")
  MacHost/                    # macOS Menüleisten-App
    ScreenCapture/            # ScreenCaptureKit (SCStream pro Display), dynamische Auflösung/FPS
    Encoding/                 # Frames → WebRTC Video-Track (H.264/HEVC Hardware via VideoToolbox)
    Input/                    # CGEvent: Maus, Klicks, Scroll, Tastatur, Modifier
    Clipboard/, Files/        # NSPasteboard-Sync, Datei-Empfang/Senden
    Permissions/              # Onboarding für Bildschirmaufnahme + Bedienungshilfen
  RemoteClient/               # iOS/iPadOS Universal-App (SwiftUI)
    DeviceList/               # Macs aus CloudKit, Online-Status
    Session/                  # Video-Renderer (Metal), Zoom/Pan, Monitor-Umschalter
    Input/                    # Trackpad-Modus + Direkt-Touch, Gesten (Rechtsklick, Scroll, Drag), Software-/HW-Tastatur inkl. Sondertasten-Leiste
    Clipboard/, Files/        # UIPasteboard-Sync, Dateien-App-Integration
```
WebRTC via Swift Package `stasel/WebRTC` (vorkompiliertes libwebrtc, iOS + macOS). Video als WebRTC-Track (Congestion Control/Bitrate-Anpassung gratis), Steuerdaten über DataChannels.

## Wichtige Rahmenbedingung Distribution
- **iOS/iPadOS-App → App Store**: unproblematisch.
- **Mac-Host → NICHT Mac App Store**: Fernsteuerung braucht Bedienungshilfen-Rechte (CGEvent-Posting), das ist in der App-Sandbox nicht erlaubt. Vertrieb wie TeamViewer/AnyDesk: Developer-ID-Signatur + Notarisierung, Download von Website.
- Voraussetzung: **bezahlter Apple Developer Account** (CloudKit-Container, Push, Notarisierung).
- Später (nicht MVP): Login-/Sperrbildschirm steuern erfordert privilegierten Helper (LaunchDaemon) – bewusst ausgeklammert.

## Meilensteine
1. **Gerüst + LAN-Prototyp** – XcodeGen-Projekt, MacRemoteKit, Host streamt Hauptdisplay via ScreenCaptureKit → WebRTC, iPad zeigt Bild, Maus/Tastatur funktionieren. Signaling vorübergehend per Bonjour im LAN.
2. **Internet** – CloudKitSignaling ersetzt Bonjour, STUN aktiv, Geräteliste mit Online-Status, Mac wacht per CloudKit-Push für Verbindungsanfrage auf.
3. **Barrieren** – TURN-Fallback (TCP/TLS 443), kurzlebige TURN-Credentials; Test über Mobilfunk-Hotspot und mit aktivem Full-Tunnel-VPN.
4. **Features** – mehrere Monitore (Umschalten + Liste), Clipboard-Sync (Text/Bilder), Dateiübertragung beidseitig (Chunked über DataChannel).
5. **Produktreife** – Onboarding/Rechte-Dialoge, Reconnect, Qualitätsstufen, Notarisierung Mac, TestFlight iOS; danach Public-DB-Pairing für Fremd-Macs und Monetarisierung.

## Verifikation
- Unit-Tests in MacRemoteKit (Protokoll-Encoding, Signaling-State-Machine mit Mock-CloudKit).
- Host lokal starten, Client im iOS-Simulator (Meilenstein 1, LAN) – Bild sichtbar, Klick/Tippen landet auf dem Mac.
- Echtes iPhone über **Mobilfunk** (WLAN aus) → Verbindung kommt zustande; ICE-Stats prüfen, ob P2P (`host/srflx`) oder Relay (`relay`).
- Mac mit aktivem VPN → Verbindung klappt, ggf. über TURN.
- Latenz/FPS-Overlay im Client zur Messung.
