# Aktueller Task: Windows-Client testen (M6, Aufgaben 24–25)

**Ziel**: Der fertig gebaute Windows-Client läuft auf dem Windows-11-PC des Nutzers, im WLAN und über die Apple-ID.

## Checkliste
- [x] Aufgabe 17: `docs/PROTOCOL.md`, Testvektoren, unabhängig in Python nachgerechnet (2026-12-04)
- [x] Aufgabe 18: Rust-Kern gegen die Testvektoren (`cargo test`)
- [x] Aufgaben 20–23: WLAN, Relay-Code, Sitzung, Zwischenablage, Dateien, Rechtstexte, Sprachen, `docs/WINDOWS.md`
- [x] Aufgabe 19: Cross-Build vom Mac, `scripts/release-windows.sh` (Setup + portables ZIP + Prüfsummen)
- [x] Oberfläche im Browser mit nachgebauter Schnittstelle geprüft (Startseite, Code-, Vergleichsdialog, Sitzungsansicht)
- [ ] Ende-zu-Ende im WLAN gegen den echten Mac-Host (braucht Authenticator-Code und Bestätigung am Mac)
- [ ] Windows 11: Setup und portabel starten, SmartScreen, Firewall, Koppeln, Sitzung, Tastatur (deutsches Layout, AltGr, ISO-Taste), Zwischenablage, Dateien
- [x] CloudKit-API-Token anlegen (gemeinsam mit dem Nutzer) – Token „Windows“, Development, 2026-12-07
- [x] Apple-ID-Anmeldung im Windows-Client (macOS-Debug-Build, Development) – klappt
- [x] Kopplung übers Internet (Debug-Host, Development) – klappt, 2026-12-07
- [ ] Sitzung übers Internet: im Mac-Log noch nicht belegt (erste Sitzung lief übers WLAN; Debug-Client mit `MACREMOTE_FORCE_RELAY=1` erzwingt den Relay-Weg)
- [x] Vor Release: Schema nach Production deployen (2026-12-08)
- [ ] Vor Release: Production-Token anlegen, GitHub-Secret und `MACREMOTE_CK_ENVIRONMENT=production`
- [x] Open Source (MIT), README mit Code signing policy, Windows-Release über GitHub Actions (D29)
- [x] Repo öffentlich, Release-Workflow grün, erstes unsigniertes Release `v0.1.0` (2026-12-07)
- [ ] SignPath Foundation: Antrag nach `docs/SIGNPATH.md` (Nutzer), dann `SIGNPATH_API_TOKEN` (Umgebung `signing`) und `SIGNPATH_ORGANIZATION_ID` setzen, `ALLOW_UNSIGNED_RELEASE` löschen, signiertes Release bauen
- [x] Vor dem ersten signierten Release: Mac-Name im öffentlichen `host-`-Record (D33, 2026-12-08)
- [x] Review-Befunde (own-review 2026-12-08): 22 FIX behoben, D29-Agent-Freigabe zurückgenommen (2026-12-08)
- [ ] GitHub: Umgebung `release` nur mit dem Nutzer als Pflicht-Reviewer; kein Agent-Token mit Release-/Admin-Rechten (Nutzer)
- [ ] Neue Signaturprüfung (exakter CN/O, Kette) im nächsten Workflow-Lauf bestätigt

## Blocker
- Windows-PC, Authenticator-Code und Apple-Developer-Login: braucht den Nutzer.

---

# Parallel (wartet auf den Nutzer): Test mit echtem iPad

**Ziel**: MacRemote auf einem echten iPad (und später iPhone) – im WLAN und über Mobilfunk.

## Checkliste
- [x] iPad Pro 11" (M4) per Kabel, Entwicklermodus an, im Team registriert, App installiert (2026-10-30)
- [x] Kopplung im WLAN per Zahlenvergleich – 14:53:28, Sitzung sofort verbunden, Bild 3024×1964
- [x] Feedback umgesetzt: Direkt-Modus Standard, Apple Pencil + Handballen, Tastatur bei Textfeld, Vollbild mit Griffen (D17)
- [ ] Bedienung: Gesten, Pencil, Tastatur automatisch, Griffe, Zoom, Zwischenablage, Dateien
- [ ] Zoom nach Umbau (2026-12-08): Pinch bleibt unter den Fingern, Pinch + seitlich ziehen verschiebt, 2-Finger-Scrollen zoomt nicht versehentlich
- [x] iPhone / iPhone Duo im Simulator: Startseite und Dialoge in allen Klappstellungen (2026-12-08)
- [ ] iPhone / iPhone Duo: Sitzung mit echtem Mac, Auf-/Zuklappen während der Sitzung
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
