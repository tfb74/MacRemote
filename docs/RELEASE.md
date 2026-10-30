# Release

iOS/iPadOS-App → App Store (TestFlight zuerst). Mac-Host → Download-DMG mit Developer ID + Notarisierung (D3, D21).

## Einmalig einrichten (Nutzer)
1. **Apple Developer Program** für Team `87G432SJNY` aktiv (bezahlt).
2. **Developer-ID-Zertifikat** (nur Account Holder): Xcode › Settings › Accounts › Team › Manage Certificates › + › „Developer ID Application“. Muss mit privatem Schlüssel im Schlüsselbund liegen (`security find-identity -v -p codesigning` zeigt „Developer ID Application: … (87G432SJNY)“) – das Skript signiert damit auch das DMG.
3. **Notarisierungs-Zugang**: App-spezifisches Passwort auf appleid.apple.com erzeugen, dann
   `xcrun notarytool store-credentials macremote-notary --apple-id <Apple-ID> --team-id 87G432SJNY`
4. **CloudKit-Schema** in der CloudKit Console von Development nach Production deployen (Container `iCloud.com.felixbaumann.macremote`). Release-Builds nutzen Production.
5. **App Store Connect**: neue App mit Bundle-ID `com.felixbaumann.macremote.client` anlegen (Name, SKU, Sprache).

## Mac-Host bauen
`scripts/release-mac.sh` → `build/release/mac/MacRemote-Host-<Version>-<Build>.dmg`
Archiv (Release, Hardened Runtime) → Export Developer ID (CloudKit Production, Push production) → App notarisieren + stapeln → DMG signieren, notarisieren, stapeln → `spctl`-Prüfung.
`SKIP_NOTARIZE=1` hält nach dem signierten Export an.

## iOS-App hochladen
`scripts/release-ios.sh` → Archiv und Upload zu App Store Connect, danach in TestFlight. `EXPORT_ONLY=1` erzeugt nur die .ipa.

## Versionen
- `MARKETING_VERSION` in `project.yml` (für beide Apps gleich) per Hand erhöhen.
- Build-Nummer setzen die Skripte aus Datum/Uhrzeit (`BUILD_NUMBER` überschreibt).

## Vor der Einreichung (App Store)
- Datenschutzerklärung-URL, Privacy-Labels (iCloud-Daten, kein Tracking).
- Screenshots iPad 13" und iPhone 6.9".
- Review-Notes: Download-Link zum Mac-Host und kurzes Video, da die Prüfer keinen Host haben.
- TURN-Zugangsdaten über Cloudflare Worker statt im Client (NEXT_STEPS 10a).
- Export-Compliance ist gesetzt: `ITSAppUsesNonExemptEncryption = false` (nur Standardverschlüsselung).
