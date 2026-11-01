# Release

iOS/iPadOS-App → App Store (TestFlight zuerst). Mac-Host → Download-DMG mit Developer ID + Notarisierung (D3, D21).

## Einmalig einrichten (Nutzer)
1. **Apple Developer Program** für Team `87G432SJNY` aktiv (bezahlt).
2. Apple-Account in Xcode angemeldet: Signierung (Developer ID, Apple Distribution) und Notarisierung laufen darüber (Cloud-Signierung), kein lokales Zertifikat und kein notarytool-Profil nötig.
4. **CloudKit-Schema** in der CloudKit Console von Development nach Production deployen (Container `iCloud.com.felixbaumann.macremote`). Release-Builds nutzen Production.
5. **App Store Connect**: neue App mit Bundle-ID `com.felixbaumann.macremote.client` anlegen (Name, SKU, Sprache).
6. **CloudKit-Sicherheit** (D27), in der CloudKit Console für Production, vor dem ersten Release und nach jeder Schema-Änderung:
   - Security Roles der Record-Typen `Host`, `PairRequest`, `Message`, `Head`: *World* nur lesen, *Authenticated* erstellen, *Creator* schreiben. Niemand außer dem Ersteller darf fremde Records ändern – darauf beruht das ganze Relay-Modell.
   - Telemetrie/Benachrichtigungen für Speicher und Anfragen der Public DB einrichten. Jeder iCloud-Nutzer kann dort Records anlegen; ein plötzlicher Anstieg heißt Missbrauch (Gegenmaßnahme: Server-to-Server-Schlüssel und Aufräum-Skript für alte Records).
   - `scripts/release-mac.sh` prüft selbst Hardened Runtime, kein `get-task-allow` und Push `production`; bricht sonst ab.

## Mac-Host bauen
`scripts/release-mac.sh` → `build/release/mac/MacRemote-Host-<Version>-<Build>.dmg`
Archiv (Release, Hardened Runtime) → Export Developer ID mit Upload zur Notarisierung (CloudKit Production, Push production) → notarisierte, gestapelte App abholen → `spctl`-Prüfung → DMG.

## iOS-App hochladen
`scripts/release-ios.sh` → Archiv und Upload zu App Store Connect, danach in TestFlight. `EXPORT_ONLY=1` erzeugt nur die .ipa.

## Stolpersteine
- MacPorts/Homebrew-`rsync` vorne im PATH bricht den Export („Copy failed“) – die Skripte setzen `/usr/bin` nach vorn.
- App Store Connect nimmt nur freigegebene Xcode-/SDK-Versionen an („Unsupported SDK or Xcode version“). Dann mit älterem Xcode bauen: `XCODE=/Applications/Xcode-27.1.app scripts/release-ios.sh` (27.1 liegt seit 2026-10-30 dort).

## Versionen
- `MARKETING_VERSION` in `project.yml` (für beide Apps gleich) per Hand erhöhen.
- Build-Nummer setzen die Skripte aus Datum/Uhrzeit (`BUILD_NUMBER` überschreibt).

## Vor der Einreichung (App Store)
- Rechtstexte (D26): Platzhalter in `Terms.md`/`Privacy.md` füllen, anwaltlich prüfen lassen (`docs/legal/README.md`), Datenschutzerklärung und Impressum als Webseite veröffentlichen und die URL eintragen.
- Privacy-Labels: Gerätekennung und Gerätename (Mac) für App-Funktionalität, nicht verknüpft mit der Identität, kein Tracking.
- Screenshots iPad 13" und iPhone 6.9".
- Review-Notes: Download-Link zum Mac-Host und kurzes Video, da die Prüfer keinen Host haben.
- TURN-Zugangsdaten über Cloudflare Worker statt im Client (NEXT_STEPS 10a).
- Export-Compliance ist gesetzt: `ITSAppUsesNonExemptEncryption = false` (nur Standardverschlüsselung).
