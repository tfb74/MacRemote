# Aktueller Task: M2 – Verbindung über das Internet ohne eigenen Server

**Ziel**: iPad/iPhone findet den Mac über iCloud und verbindet sich auch außerhalb des WLANs (P2P per STUN). Branch: `m2-cloudkit`.

## Checkliste
- [x] Entitlements (iCloud/CloudKit, Push) + `UIBackgroundModes: remote-notification`, automatische Signierung (D10)
- [x] `CloudKitMailbox` + `CloudKitSignalingChannel` im Kit, Tests für Datensatz-Abbildung (7/7 grün)
- [x] `PeerSession` bündelt Kandidaten für CloudKit (D11)
- [x] Host: Präsenz-Heartbeat, eingehende Cloud-Sitzungen, Absender-Prüfung (D12), Push-Empfang, iCloud-Status im Menü
- [x] Client: Liste aus Bonjour + iCloud, Weg-Auswahl per Kontextmenü, Push-Empfang
- [x] Beide Apps kompilieren (ohne Signierung geprüft)
- [ ] Signierter Build mit Provisioning-Profil (blockiert, siehe unten)
- [ ] Test: Host meldet sich in iCloud an („iCloud: erreichbar von unterwegs“)
- [ ] Test im Simulator: Mac erscheint mit iCloud-Symbol, „Über iCloud verbinden“ → Bild
- [ ] Test mit echtem iPhone über Mobilfunk (WLAN aus) → Overlay zeigt „Internet P2P“

## Blocker
- **Apple Program License Agreement**: Xcode meldet „PLA Update available … agree to the latest Program License Agreement“. Muss der Nutzer unter developer.apple.com/account akzeptieren. Danach: `xcodebuild … -allowProvisioningUpdates build` (legt Profil und iCloud-Container an).
- Für den Simulator-Test muss im Simulator (Einstellungen) dieselbe Apple-ID wie am Mac bei iCloud angemeldet sein.

## Hinweise
- Compile-Check ohne Signierung: `xcodebuild … -derivedDataPath build/nosign CODE_SIGNING_ALLOWED=NO build` (nicht ausführen – ohne Entitlement stürzt `CKContainer` ab).
- Ein laufender alter Host (M1-Build) bleibt bis dahin nutzbar.
