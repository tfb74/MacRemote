# MacRemote für Windows (M6, D28)

Windows-Client, mit dem man vom PC aus einen Mac mit MacRemote Host steuert. Windows als Host ist kein Ziel.

## Für Nutzer

### Installieren
Zwei Varianten, beide ohne Administratorrechte:

| Datei | Wofür |
|---|---|
| `MacRemote-<Version>-Setup.exe` | Installation für den aktuellen Windows-Nutzer (Startmenü, Deinstallation über „Apps“). |
| `MacRemote-<Version>-Portable.zip` | Entpacken und `MacRemote.exe` starten. Daten liegen in `data\` daneben (USB-Stick geeignet). |

Downloads: [Releases](https://github.com/tfb74/MacRemote/releases). Exe und Setup sind von **SignPath Foundation** signiert (D29). Ob eine Datei echt ist, zeigt nur diese Signatur: Rechtsklick auf die Datei → **Eigenschaften → Digitale Signaturen**. Dort muss als Signaturgeber „SignPath Foundation“ stehen und unter „Details“ „Die digitale Signatur ist gültig“. In PowerShell:
```powershell
Get-AuthenticodeSignature .\MacRemote-0.1.0-Setup.exe | Format-List Status, SignerCertificate
```
`Status` muss `Valid` sein, der Signaturgeber `CN=SignPath Foundation, O=SignPath Foundation, …`. Fehlt die Signatur oder ist sie ungültig, die Datei nicht starten.

`SHA256SUMS.txt` zeigt nur, dass eine Datei vollständig und unbeschädigt heruntergeladen wurde. Echtheit belegt sie nicht, denn sie liegt am selben Ort wie die Dateien und könnte mit ihnen zusammen ausgetauscht werden:
```powershell
Get-FileHash .\MacRemote-0.1.0-Setup.exe -Algorithm SHA256
```
v0.1.0 war das einzige unsignierte Release; dafür gibt es keinen Echtheitsnachweis.

Beim ersten Start fragt die Windows-Firewall eventuell nach dem Zugriff auf **private Netzwerke**. Mit „Zulassen“ werden Macs im WLAN gefunden. Ohne diese Freigabe geht nur der Internet-Weg.

Voraussetzung ist die Microsoft Edge WebView2 Runtime. Unter Windows 11 und aktuellem Windows 10 ist sie vorhanden; das Setup lädt sie sonst nach.

### Koppeln und verbinden
- **Im WLAN:** Der Mac erscheint unter „In diesem Netzwerk“. Auf „Koppeln“ klicken, dann den Authenticator-Code eingeben und die Vergleichszahl auf beiden Geräten bestätigen.
- **Übers Internet:** Zuerst „Mit Apple-ID anmelden“, und zwar mit derselben Apple-ID wie auf dem Mac. Dann „Über das Internet koppeln …“ wählen und die MacRemote-ID vom Mac sowie den Code eingeben. Die Zahl wird am Mac bestätigt.
- Danach „Verbinden“. Pro Anmeldung braucht es einen Code; der Mac merkt sich die Sitzung 12 Stunden.

### Bedienung
- **Maus:** Linke und rechte Taste, Ziehen, Doppel- und Dreifachklick (über die Klickzahl in `click`) und Mausrad. Der Mac zeichnet seinen Zeiger ins Bild, darum ist der Windows-Zeiger über dem Bild ausgeblendet.
- **Tastatur:**
  - Tasten gehen nach ihrer Lage auf der Tastatur an den Mac; das Tastaturlayout des Macs entscheidet über das Zeichen.
  - Standard: **Strg wirkt als ⌘**, die Windows-Taste als Control. Strg+C/V/Z verhalten sich also wie gewohnt.
  - AltGr-Zeichen (@, €, {, …) werden als Text gesendet.
  - Windows-Taste, Alt+Tab und Strg/Alt+Esc fängt die App ab, solange ihr Fenster vorn ist (abschaltbar).
  - Strg+Alt+Entf bleibt immer bei Windows.
- **Menü „Tasten“:** ⌘Tab, ⌘Leertaste, Mission Control, Bildschirm sperren.
- **Zwischenablage:** Text und Bilder in beide Richtungen (abschaltbar). Was ein Passwort-Manager als privat markiert, bleibt auf dem PC. Gemeint sind die Windows-Formate `ExcludeClipboardContentFromMonitorProcessing` sowie `CanIncludeInClipboardHistory`/`CanUploadToCloudClipboard` mit dem Wert 0.
- **Dateien:**
  - Zum Mac: „Datei senden …“ oder per Drag-and-drop aufs Bild; sie landen auf dem Mac in Downloads › MacRemote.
  - Vom Mac: landen im Windows-Ordner „Downloads“. Sie tragen die Markierung „aus dem Internet“ (Mark-of-the-Web), wie ein Browser-Download. Windows prüft sie also vor dem Öffnen mit SmartScreen, und Office öffnet sie in der geschützten Ansicht. Liegt „Downloads“ auf einem Laufwerk ohne diese Markierung (FAT/exFAT), wird die Datei nicht gespeichert.
- **Aufwecken:** Kennt die App die Netzwerkdaten des Macs aus einer früheren Sitzung, erscheint „Aufwecken“ (Wake-on-LAN, nur im selben Netz).

### Wo die Daten liegen
- Installiert: `%APPDATA%\MacRemote\state.bin`.
- Portabel: `data\state.bin` neben der Exe.

Ist die Datei nicht lesbar (DPAPI-Fehler, beschädigt), legt die App sie als `state-unreadable-<Zeit>.bin` daneben und beginnt neu; sie überschreibt sie nie. Die Datei ist mit DPAPI an den Windows-Nutzer gebunden. Kopiert auf einen anderen PC oder in ein anderes Konto ist sie unlesbar, und man muss neu koppeln.

## Für Entwickler

### Aufbau
- `WindowsClient/src-tauri`: Rust (Tauri 2). Enthält Protokoll (`proto/`), Bonjour und TCP-Handshake (`lan.rs`), Relay über CloudKit Web Services (`relay.rs`), Sitzungssteuerung (`controller.rs`), Speicher (`store.rs`, DPAPI), Dateien, Zwischenablage, Wake-on-LAN und den Systemtasten-Hook.
- `WindowsClient/ui`: HTML/JS im WebView2. Enthält WebRTC, Video, Eingabe, Dateikanal und alle Dialoge. Es gibt keinen Build-Schritt.
- Kompatibilität zum Swift-Kit: `Packages/MacRemoteKit/TestVectors/protocol-v1.json` (siehe `docs/PROTOCOL.md`).

### Werkzeuge (Mac)
```bash
brew install rustup nsis mingw-w64 node
rustup-init -y && rustup target add x86_64-pc-windows-gnu
cargo install tauri-cli --version 2.13.0 --locked   # pinned, release-windows.sh checks it
```

### Tests
```bash
cd WindowsClient/src-tauri && cargo test           # Vektoren, Controller gegen Test-Mac, Fenster-Berechtigungen
cd WindowsClient/ui && node --test tests/*.test.mjs  # Nachrichten, Tastentabelle, SHA-256, Dateiempfang
```
Oberfläche im Browser ansehen, ohne Tauri, mit nachgebauter Schnittstelle:
```bash
cd WindowsClient/ui && python3 -m http.server 8765
# http://localhost:8765/tests/preview.html?lang=de   (Parameter: consent, relay=ready|unconfigured|error)
```
Nativ auf dem Mac starten (zum Ausprobieren gegen den echten Host im WLAN): `cargo build` und dann `target/debug/macremote`. Mit einer Datei `portable` daneben landen die Daten in `target/debug/data`.

### Release
```bash
MACREMOTE_CK_API_TOKEN=… scripts/release-windows.sh
```
Ergebnis in `build/release/windows/`: Setup-Exe, portables ZIP und `SHA256SUMS.txt`. Lokal gebaut, unsigniert.

Offizielle Releases baut GitHub Actions (`.github/workflows/windows-release.yml`, D29): manuell starten oder Tag `v<Version>` pushen (muss zu `tauri.conf.json` passen; der Tag erzeugt das GitHub-Release). Einstellungen im Repo:
- Secret `MACREMOTE_CK_API_TOKEN` (liegt nur dort, damit er nicht im Repo steht; öffentlich ist er trotzdem, siehe unten) und Variable `MACREMOTE_CK_ENVIRONMENT` (`development` bis das Schema in Production liegt). Ist der Token gesetzt, muss die Variable gesetzt sein, sonst bricht der Build ab.
- Signieren: Secret `SIGNPATH_API_TOKEN` und Variable `SIGNPATH_ORGANIZATION_ID`. Fehlen sie, bleibt alles unsigniert. Signiert wird nur auf dem Standardzweig und für `v*`-Tags.
- Ein Tag ohne Signatur bricht ab, und `publish` läuft nur, wenn `finish` die Signatur von SignPath Foundation an Exe und Setup bestätigt hat. Keine Einstellung schaltet das ab (D29). v0.1.0 war das einzige unsignierte Release.
- Jobs: `build` (kompiliert, testet) → `sign-exe` → `package` (packt die Exe unverändert ins Setup, ohne neu zu kompilieren) → `sign-setup` → `finish` (Prüfungen, ZIP, Prüfsummen) → `publish`. Nur die Sign-Jobs sehen den SignPath-Token (Umgebung `signing`, nur Standardzweig und `v*`-Tags); sie führen keinen Projektcode aus.
- Veröffentlicht wird im Job `publish` mit der Umgebung `release` (nur `v*`-Tags). Freigeben darf nur der Nutzer als Required Reviewer, nie ein Agent; kein Agent-Token hat Release- oder Admin-Rechte. Ein Ruleset erlaubt nur Admins, `v*`-Tags anzulegen, zu verschieben oder zu löschen. Der Tag muss auf einem Commit des Standardzweigs liegen.
- Offen: Der NSIS-Uninstaller im Setup bleibt unsigniert (er entsteht beim Packen; ihn zu signieren bräuchte eine Signatur mitten im NSIS-Lauf). Auf Rechnern mit Smart App Control kann das Deinstallieren darum blockiert werden.
- Werkzeuge sind fest (Runner `windows-2025`, Rust 1.100.1, Node 22.23.5, tauri-cli 2.13.0) und werden bei jedem Lauf neu installiert; der Workflow nutzt keinen Cache. MSVC bindet den WebView2-Loader in die Exe; eine `WebView2Loader.dll` daneben bricht den Build ab. Das Setup wird mit `--no-binary-patching` gebaut, damit die signierte Exe darin unverändert bleibt; der Workflow prüft die Signatur der Exe im Setup.
- In SignPath: Projekt `MacRemote`, Signing Policy `release-signing`, Artifact Configurations `exe` (eine PE-Datei) und `setup` (eine PE-Datei), Trusted Build System „GitHub.com“. Jede Anfrage gibt der Nutzer in SignPath frei; der Workflow wartet bis zu einer Stunde.

### Internet-Zugang (CloudKit Web Services)
Der Mac nutzt den Container `iCloud.com.felixbaumann.macremote`, Public Database. Windows spricht dieselben Records über die Web-API an.

Einmalig richtet der Entwickler das in der CloudKit Console ein (nicht jeder Nutzer):
1. CloudKit Console → Container → **Tokens & Keys** → **API Tokens** → neu anlegen.
2. Name z. B. „Windows“.
3. Bei **Sign in Callback** „URL Redirect“ wählen, mit genau dieser Adresse: `https://macremote.invalid/callback`. Die App nimmt das Token nur von diesem Host (`signin.rs`) und lädt die Seite nie. Das Anmeldefenster zeigt sonst nur https-Seiten von Apple und darf keine App-Befehle aufrufen (`build.rs`, `capabilities/default.json`).
4. Zuerst die Umgebung **Development** testen. Vor dem Release das Schema nach Production deployen und dann `MACREMOTE_CK_ENVIRONMENT=production` setzen (das ist der Standard).
5. Den Token beim Build über `MACREMOTE_CK_API_TOKEN` setzen. Er ist **öffentlich**: Er steckt in jeder Exe und lässt sich auslesen. Er gehört trotzdem nicht ins Repo, damit er sich austauschen lässt.
   - Schutz geben allein die Security Roles und die Daten: `_world` darf nur lesen, `_icloud` nur anlegen, `_creator` nur eigene Records ändern. Relay-Records sind mit den Schlüsseln aus der Kopplung verschlüsselt; ohne sie erfährt man nur, dass es Records gibt und wann (der `host-`-Record nennt den Mac nur „Mac“, den echten Namen gibt es erst nach der Kopplung verschlüsselt, D33). Neue Record-Typen müssen das genauso halten.
   - Missbrauch (Fluten der Public DB) zeigt die CloudKit Console unter Usage. Dann Token austauschen: neuen Token anlegen, Secret ersetzen, Release bauen, alten Token löschen. Ältere Clients verlieren dann den Internet-Weg, bis sie aktualisiert sind; WLAN geht weiter.

Ohne Token baut die App normal. Sie zeigt dann „kein Internetzugang eingerichtet“, und das WLAN funktioniert weiter. Zum Testen kann in **Debug-Builds** `cloudkit.json` mit `{"apiToken": "…", "environment": "development"}` im Datenordner liegen; Release-Builds lesen die Datei nicht (sonst könnte eine Datei auf dem USB-Stick den eingebauten Token ersetzen). `environment` muss genau `development` oder `production` sein, sonst bleibt der Internet-Weg aus. Liegt der Mac im selben Netz, nimmt der Client das WLAN. Um den Relay-Weg trotzdem zu testen, einen Debug-Build mit `MACREMOTE_FORCE_RELAY=1` starten (Release-Builds kennen den Schalter nicht).

### Ereignisse Rust → Oberfläche
| Ereignis | Inhalt |
|---|---|
| `session` | `{type}` mit `connecting`, `comparing{code, confirmHere, name}`, `waitingForMac`, `paired{mac, route}`, `accepted{route, mac}`, `needsCode{reason?, key?}`, `signal{message}`, `ended{reason, text?, key?}` (über das Relay zusätzlich `relayTimedOut`: keine Antwort vom Mac in 60 s, und `relaySendFailed`: eine Nachricht ließ sich nicht schreiben) |
| `macs-changed` | Liste neu laden (`macs`) |
| `relay` | `{status: unconfigured \| signedOut \| ready \| error, message?}` |
| `syskey` | `{code, down}`: abgefangene Systemtaste (`KeyboardEvent.code`) |

### Offene Punkte
- Ablauf der Apple-Anmeldung im WebView2-Fenster, Lebensdauer des `ckWebAuthToken`: erst mit echtem Token prüfbar.
- ISO-Taste links neben Y (`IntlBackslash`) und `^` (`Backquote`): Auf dem iPad waren die Codes 10 und 50 vertauscht. Das ist auf einer deutschen PC-Tastatur zu prüfen.
- Die Rechtstexte nennen bisher nur iPad/iOS als Client.
