# Aktueller Task: Test mit echtem iPad

**Ziel**: MacRemote auf einem echten iPad (und später iPhone) – im WLAN und über Mobilfunk.

## Checkliste
- [ ] iPad per Kabel/WLAN mit Xcode verbinden, Entwicklermodus am iPad an, App installieren
- [ ] Kopplung im WLAN per Zahlenvergleich
- [ ] Bedienung: Gesten, Tastatur, Zoom, Zwischenablage, Dateien
- [ ] WLAN am iPad aus → über iCloud verbinden (Code) → Verbindungsanzeige: „Internet P2P“
- [ ] Ergebnisse und Auffälligkeiten ins WORKLOG

## Zurückgestellt
- TURN-Relay (D16): gebaut, braucht Cloudflare-Key – Nutzer will vorerst keinen. Ohne Relay klappt die Verbindung in den meisten Netzen; bei Full-Tunnel-VPN oder strenger Firmen-Firewall evtl. nicht.

## Hinweise
- Signierte Builds: `xcodebuild … -allowProvisioningUpdates -allowProvisioningDeviceRegistration build` (registriert das iPad im Team).
- Logs: siehe CLAUDE.md.
