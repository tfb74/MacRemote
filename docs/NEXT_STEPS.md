# Nächste Schritte

Reihenfolge = Priorität. Oberster Punkt wird nach Abschluss von CURRENT_TASK dorthin verschoben.

## M1 – Abrundung
3. Direkt-Modus bei Zoom: Ansicht verschieben (z. B. Drei-Finger-Wischen oder Rand-Folgen).
3a. Schärfe beim Zoomen: Stream ist auf 2560 px begrenzt – bei Zoom > 1 ggf. nur den sichtbaren Ausschnitt in voller Auflösung streamen (`SCStreamConfiguration.sourceRect`).
3b. Host: Aufnahmefehler an den Client melden (heute bleibt das Bild dann nur schwarz).
3c. Kontrollierter Test von Tastatur/Rechtsklick/Drag/Scrollen, z. B. gegen ein eigenes Test-Fenster auf dem Mac.

## M4 (vorgezogen möglich, braucht keinen Account)
- Clipboard-Sync und Dateiübertragung können vor M2 gebaut werden, falls der Account noch fehlt.

## M2 – Internet ohne eigenen Server
5. (M2-Code steht, siehe CURRENT_TASK – Tests nach PLA-Zustimmung.)
6. CloudKit-Schema für Production deployen (CloudKit Console), bevor TestFlight/App Store.
7. Host-Präsenz beim Beenden auf „offline“ setzen (lastSeen in die Vergangenheit), damit die Liste sofort stimmt.
8. Bonjour-TXT-Record mit Geräte-ID, damit LAN- und iCloud-Eintrag per ID statt per Name zusammengeführt werden.

## M3 – Barrieren
9. TURN-Credentials (Cloudflare Realtime TURN) – kurzlebig; Ausgabe ohne eigenen Server klären (z. B. Cloudflare Worker oder CloudKit-Public-Record mit rotierendem Schlüssel → DECISIONS).
10. ICE-Policy: TURN über TCP/TLS 443 als Fallback; Tests: Mobilfunk, Hotspot, Full-Tunnel-VPN.

## M4 – Features
11. Clipboard-Sync (Text, Bilder) – neue `ControlMessage`-Fälle, NSPasteboard/UIPasteboard.
12. Dateiübertragung – eigener DataChannel „files“, Chunks à 16 KB, Fortschritt, Dateien-App/Share-Sheet.

## M5 – Produktreife
13. Onboarding für Rechte, Autostart (SMAppService), Einstellungen.
14. Developer-ID-Signatur + Notarisierung (Mac), TestFlight (iOS).
15. Pairing fremder Macs (Public DB + Einmal-PIN), Monetarisierung.
