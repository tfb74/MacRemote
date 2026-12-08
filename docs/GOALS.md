# Ziele

## Vision
Macs und Windows-PCs steuern – vom iPad, iPhone, Mac oder Windows-PC aus, in jeder Richtung (D32). Wie TeamViewer, aber schnell, sicher und ohne eigenen Server. Funktioniert überall: im WLAN, über Mobilfunk, in fremden Netzen und auch dann, wenn der Mac in einem VPN hängt.

## Produktziele
1. **Steuerung**: flüssiges Live-Bild (≥ 30 fps, scharfer Text; Ausnahme, Entscheidung 2026-10-30: im Bildprofil „Automatisch“ darf die Rate auf 15 fps fallen bei Mobilfunk/Hotspot, Datensparmodus, Stromsparmodus, Wärme oder Akku ≤ 20 % ohne Ladekabel; „Beste Qualität“ bleibt jederzeit wählbar), Maus per Touch (Trackpad- und Direkt-Modus), Tastatur (Soft- und Hardware), Scrollen, Drag.
2. **Mehrere Monitore**: Umschalten zwischen allen Displays des Macs.
3. **Zwischenablage & Dateien**: Text/Bilder synchronisieren, Dateien in beide Richtungen.
4. **Überall erreichbar**: P2P via WebRTC/ICE, Fallback über TURN (TLS 443) für VPN/Firmennetze.
5. **Kein eigener Server**: Signaling über CloudKit, STUN öffentlich, TURN als gemieteter Dienst.
6. **Sicher**: Ende-zu-Ende-verschlüsselt (DTLS-SRTP), jede Verbindung am Mac freigegeben bzw. nur eigene Apple-ID.
7. **Vertrieb**: iOS-App im App Store, Mac-Host per Developer ID + Notarisierung (nicht Mac App Store, siehe DECISIONS).

## Qualitätsziele
- Eingabe-Latenz im LAN < 50 ms, über Internet < 150 ms.
- Verbindungsaufbau < 5 s.
- Keine Abstürze beim Trennen/Wiederverbinden.

## Nicht-Ziele (vorerst)
- Steuerung des Login-/Sperrbildschirms (braucht privilegierten Helper).
- Android.
- Windows: UAC-Abfragen, Sperr- und Anmeldebildschirm bedienen (braucht SYSTEM-Dienst mit Adminrechten, M9).
- Audio-Streaming.

## Meilensteine
| # | Meilenstein | Status |
|---|---|---|
| M1 | LAN: Bild, Maus/Tastatur, Zoom, Reconnect | fertig |
| M2 | Internet ohne eigenen Server: Relay in der Public DB, Kopplung (Zahlenvergleich/Authenticator), Sitzungs-Token | fertig (Mobilfunk-Test mit echtem iPhone offen) |
| M3 | Barrieren: TURN-Fallback für VPN/Firmennetze | offen – braucht Cloudflare-Account |
| M4 | Mehrere Monitore, Zwischenablage (Text + Bild), Dateien | fertig |
| M5 | Produktreife: Onboarding, Einstellungen, Notarisierung, TestFlight, CloudKit-Schema Production | Onboarding/Einstellungen fertig, Rest offen |
| M6 | Windows-Client: portabel oder Installer ohne Adminrechte, erst WLAN, dann Internet (D28) | Code steht, Tests offen |
| M7 | Mac-Client: macOS-Ziel von `RemoteClient` (Mac → Mac, Mac → Windows) (D32) | geplant |
| M8 | Windows-Host in der Windows-App, ohne Adminrechte (iOS/Mac/Windows → Windows) (D32) | geplant |
| M9 | Optional: Windows-Dienst für UAC und Anmeldebildschirm (Adminrechte) | zurückgestellt |
