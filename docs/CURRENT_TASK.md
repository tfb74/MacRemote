# Aktueller Task: Test mit echtem iPad

**Ziel**: MacRemote auf einem echten iPad (und später iPhone) – im WLAN und über Mobilfunk.

## Checkliste
- [x] iPad Pro 11" (M4) per Kabel, Entwicklermodus an, im Team registriert, App installiert (2026-10-30)
- [x] Kopplung im WLAN per Zahlenvergleich – 14:53:28, Sitzung sofort verbunden, Bild 3024×1964
- [x] Feedback umgesetzt: Direkt-Modus Standard, Apple Pencil + Handballen, Tastatur bei Textfeld, Vollbild mit Griffen (D17)
- [ ] Bedienung: Gesten, Pencil, Tastatur automatisch, Griffe, Zoom, Zwischenablage, Dateien
- [ ] WLAN am iPad aus → über iCloud verbinden (Code) → Verbindungsanzeige: „Internet P2P“
- [ ] Ergebnisse und Auffälligkeiten ins WORKLOG

## Blocker
- Akku-Messung Energiesparen (Spec T8): je 30–60 min „Beste Qualität“ und „Energiesparen“, ruhiges Bild und Video in Schleife, Helligkeit fix 50 %, ohne Kabel – braucht dich am iPad.

## Zurückgestellt
- TURN-Relay (D16): gebaut, braucht Cloudflare-Key – Nutzer will vorerst keinen. Ohne Relay klappt die Verbindung in den meisten Netzen; bei Full-Tunnel-VPN oder strenger Firmen-Firewall evtl. nicht.

## Hinweise
- iPad-Build: `xcodebuild … -destination 'id=00008132-000265203485001C' -allowProvisioningUpdates -allowProvisioningDeviceRegistration build`, dann `xcrun devicectl device install app --device <UDID> build/Build/Products/Debug-iphoneos/RemoteClient.app`.
- Signierte Builds: `xcodebuild … -allowProvisioningUpdates -allowProvisioningDeviceRegistration build` (registriert das iPad im Team).
- Logs: siehe CLAUDE.md.
