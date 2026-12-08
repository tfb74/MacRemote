# Windows-Signatur über SignPath Foundation (D29)

Was der Nutzer selbst erledigt; der Workflow ist fertig und signiert, sobald die Einstellungen da sind.

## 1. Voraussetzungen (erledigt am 2026-12-07)
- Repo `tfb74/MacRemote` öffentlich, Lizenz MIT, README mit „Code signing policy“.
- Erstes unsigniertes Release `v0.1.0` auf GitHub (SignPath verlangt ein bereits veröffentlichtes Projekt).
- Umgebungen `signing` (nur `m2-cloudkit` und `v*`-Tags) und `release` (Freigabe nur durch den Nutzer als Pflicht-Reviewer, nie durch einen Agent; nur `v*`-Tags); Ruleset „Release tags“ (nur Admins legen `v*`-Tags an).

## 2. Zwei-Faktor-Anmeldung
- GitHub: Settings → Password and authentication → Two-factor authentication muss aktiv sein.
- Bei SignPath nach dem Anlegen des Kontos ebenfalls 2FA einschalten.

## 3. Antrag (abgeschickt am 2026-12-08, Formular signpath.org/apply)
1. https://signpath.org/apply öffnen und ausfüllen:
   - Projekt: MacRemote, Repository `https://github.com/tfb74/MacRemote`, Lizenz MIT.
   - Beschreibung: „Remote control for your own Mac from iPad, iPhone and Windows. Every device must be paired on the Mac (authenticator code and number confirmed on both screens); sessions are visible on the Mac and logged.“
   - Zu signieren: `MacRemote.exe` und `MacRemote-<Version>-Setup.exe` (NSIS), gebaut von GitHub Actions (`.github/workflows/windows-release.yml`).
   - Rollen: Felix Baumann (Author, Reviewer, Approver).
2. Auf die Freigabe warten (Dauer nennt SignPath nicht). Antwort kommt an die private Adresse des Nutzers.

## 4. Nach der Freigabe in SignPath einrichten
- GitHub-App von SignPath für `tfb74/MacRemote` installieren und das Trusted Build System „GitHub.com“ mit dem Projekt verknüpfen.
- Projekt-Slug `MacRemote`.
- Signing Policy `release-signing` mit manueller Freigabe (Approver: du).
- Artifact Configurations: `exe` (eine PE-Datei `MacRemote.exe`) und `setup` (eine PE-Datei `*.exe`). Meist liefert SignPath passende Vorlagen; sonst helfe ich beim XML.
- Einen API-Token für einen CI-User anlegen, der Signieranfragen stellen darf.

## 5. In GitHub eintragen
```bash
gh secret set SIGNPATH_API_TOKEN --repo tfb74/MacRemote --env signing
gh variable set SIGNPATH_ORGANIZATION_ID --repo tfb74/MacRemote --body "<Organization ID aus SignPath>"
gh variable delete ALLOW_UNSIGNED_RELEASE --repo tfb74/MacRemote
```
Der erste Befehl fragt den Token ab, er landet so nicht in der Shell-History.

## 6. Signiertes Release
- Version in `WindowsClient/src-tauri/tauri.conf.json` erhöhen, committen, pushen.
- Tag `v<Version>` auf dem Standardzweig pushen. Der Workflow schickt Exe und Setup nacheinander an SignPath; jede Anfrage dort freigeben, dann das Release unter „Environments › release“ freigeben.
- Der Workflow prüft, dass Exe, Setup und die Exe im Setup von „SignPath Foundation“ signiert sind.

## Noch offen vor dem ersten signierten Release
- ~~Mac-Name im öffentlichen `host-`-Record~~: erledigt (D33, 2026-12-08). Der Mac-Host mit dieser Änderung muss vor dem signierten Windows-Release ausgeliefert sein.
- CloudKit-Schema nach Production: deployt am 2026-12-08 (Head, Host, Message, PairRequest; ungenutzte `Device`/`Signal` vorher aus Development gelöscht). Noch offen: Production-Token anlegen, als `MACREMOTE_CK_API_TOKEN` eintragen, `MACREMOTE_CK_ENVIRONMENT` auf `production` stellen.
