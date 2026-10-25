# Aktueller Task: M2 – Fernzugriff per MacRemote-ID + Authenticator (D13)

**Ziel**: iPad/iPhone verbindet sich über das Internet mit dem Mac, unabhängig von Apple-IDs, abgesichert per TOTP. Branch: `m2-cloudkit`.

## Checkliste
- [x] Private-DB-Signaling (D10) gebaut und verifiziert (Bild über iCloud-Signaling, ~7 s) – dann ersetzt, weil es gleiche Apple-ID voraussetzt
- [x] TOTP (RFC 6238) inkl. Einmal-Nutzung und Sperre nach 5 Fehlversuchen; Tests mit RFC-Vektoren
- [x] Curve25519-Kopplung, ChaChaPoly-Kanäle, `RelayMailbox` in der Public DB (nur Zugriff per Record-ID)
- [x] Host: MacRemote-ID im Menü, Fenster „Authenticator einrichten“ (QR + Geheimnis), Schalter „Code bei jeder Verbindung“, gekoppelte Geräte entkoppeln
- [x] Client: „Mac hinzufügen“ (ID + Code), gekoppelte Macs in der Liste, Code-Abfrage beim Verbinden (iOS-Autofill `oneTimeCode`)
- [x] Test Kopplung mit falschem Code: Mac lehnt ab, iPad zeigt „Falscher Code.“ (15:17)
- [x] Fix: korrekter Code wurde als „Mac nicht bereit.“ abgelehnt
- [x] Kopplung per Zahlenvergleich (D14) im WLAN und über das Relay gebaut
- [x] WLAN-Zahlenvergleich: beide Geräte zeigten 647 418, am Mac bestätigt → gekoppelt, Sitzung startet sofort (15:33)
- [ ] Kopplung mit echtem Authenticator-Code erneut testen
- [x] Verbindung über iCloud mit Authenticator-Code → Bild (hello 15:37:19, verbunden 15:37:24); falscher Code wird in ~3 s abgelehnt
- [ ] Test mit echtem iPhone über Mobilfunk → Overlay „Internet P2P“
- [ ] UI: Formular „Mac hinzufügen“ springt beim Ein-/Ausblenden der Tastatur (Simulator) – prüfen

- [x] UX: Unterzeile in der Liste zeigt, welchen Weg ein Tipp nimmt
- [x] Offline beim Beenden, Aufnahmefehler-Hinweis, Zusammenführen per Geräte-ID, Zwischenablage (Text)

## Blocker
- Echter Code nur durch den Nutzer (Authenticator-App).

## Hinweise
- MacRemote-ID dieses Macs: `defaults read com.felixbaumann.macremote.host relay.macID`
- Signierte Builds: `xcodebuild … -allowProvisioningUpdates build`; iOS-App-ID braucht einmal einen Geräte-Build (`-destination 'generic/platform=iOS'`), damit sie mit dem Container verknüpft wird.
- Simulator-Logs: `xcrun simctl spawn <UDID> log show --last 2m --info --predicate 'subsystem == "com.felixbaumann.macremote"'`.
