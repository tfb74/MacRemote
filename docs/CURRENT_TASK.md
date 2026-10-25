# Aktueller Task: M2 – Verbindung über das Internet ohne eigenen Server

**Ziel**: iPad/iPhone findet den Mac über iCloud und verbindet sich auch außerhalb des WLANs (P2P per STUN). Branch: `m2-cloudkit`.

## Checkliste
- [x] Entitlements (iCloud/CloudKit, Push) + `UIBackgroundModes: remote-notification`, automatische Signierung (D10)
- [x] `CloudKitMailbox` + `CloudKitSignalingChannel` im Kit, Tests für Datensatz-Abbildung (7/7 grün)
- [x] `PeerSession` bündelt Kandidaten für CloudKit (D11)
- [x] Host: Präsenz-Heartbeat, eingehende Cloud-Sitzungen, Absender-Prüfung (D12), Push-Empfang, iCloud-Status im Menü
- [x] Client: Liste aus Bonjour + iCloud, Weg-Auswahl per Kontextmenü, Push-Empfang
- [x] Beide Apps kompilieren (ohne Signierung geprüft)
- [x] Signierter Build mit Provisioning-Profil (Mac als Gerät registriert: `-allowProvisioningDeviceRegistration`)
- [x] Host meldet sich in iCloud an – nach ~1 min, weil der neue Container erst verteilt werden musste (automatische Wiederholung alle 30 s)
- [x] Client reagiert auf iCloud-Anmeldung/-Abmeldung (`CKAccountChanged`) und prüft ohne Account alle 30 s neu
- [x] Test im Simulator: Mac mit WLAN- + iCloud-Symbol in der Liste, „Über iCloud verbinden“ → Bild. hello nach ~2 s am Mac, verbunden nach ~7 s (15:08, zalaris-Apple-ID auf beiden Seiten)
- [ ] Test mit echtem iPhone über Mobilfunk (WLAN aus) → Overlay zeigt „Internet P2P“

## Blocker
- Simulator und Mac waren mit **verschiedenen Apple-IDs** bei iCloud (CloudKit-User `_12ca…` vs `_34a2…`). Private DB → beide brauchen dieselbe Apple-ID. Nutzer stellt den Simulator auf die Mac-ID um. Prüfen: Log-Zeile „iCloud user: …“ muss auf beiden Seiten gleich sein.
- Client-Abruf scheitert mit `Permission Failure (2007) – Invalid bundle ID for container`. App-ID des Clients war nie mit dem Container verknüpft (Simulator-Builds legen kein Profil an) → per Geräte-Build (`-destination 'generic/platform=iOS'`) nachgeholt; Profil enthält den Container jetzt. Wartet auf Verteilung bei Apple.
- Developer-Team (felix@baumannheim.de) muss NICHT der iCloud-Account sein – egal für CloudKit.

## Hinweise
- Signierte Builds: `xcodebuild … -allowProvisioningUpdates build`.
- Simulator-Logs: `xcrun simctl spawn <UDID> log show --last 2m --info --predicate 'subsystem == "com.felixbaumann.macremote"'`.
- Compile-Check ohne Signierung: `xcodebuild … -derivedDataPath build/nosign CODE_SIGNING_ALLOWED=NO build` (nicht ausführen – ohne Entitlement stürzt `CKContainer` ab).
- Ein laufender alter Host (M1-Build) bleibt bis dahin nutzbar.
