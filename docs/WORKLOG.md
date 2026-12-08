# Worklog

Neueste Einträge oben.

## 2026-12-08 – CloudKit-Schema nach Production
- Record-Typen `Device` und `Signal` (Reste aus M2, von keiner App mehr genutzt) aus Development gelöscht, damit sie nicht dauerhaft in Production landen (Entscheidung Nutzer).
- Deployt: `Head`, `Host`, `Message`, `PairRequest` mit Indizes; Rollen `_world` lesen, `_icloud` anlegen, `_creator` schreiben.
- Offen: Production-Token anlegen und in GitHub eintragen, `MACREMOTE_CK_ENVIRONMENT=production`. Bis dahin spricht der Windows-Client mit Development, Release-Apps (Mac, iOS) mit Production – sie sehen sich über iCloud nicht.

## 2026-12-08 – Windows-Host: Bild, Einbindung, Probelauf auf dem Mac (M8, D34)
- Host-Kern (efc7e89): Handshake/Kopplung mit Zahlenvergleich, Authenticator (TOTP), Sitzungs-Token, Bonjour, Eingabe per `SendInput`, Tastenumsetzung.
- Bild unbeaufsichtigt (595f267): DXGI Desktop Duplication mit Mauszeiger, BGRA→NV12, H.264 über Media Foundation, webrtc-rs mit `control`/`files`, Keyframe auf PLI, `displays` und `videoLimits`. Loopback-Test mit echtem webrtc-rs-Client: Steuernachricht und RTP kommen an.
- Einbindung (c6fde1d): Tauri-Plugin `host` in `lib.rs`, Karte „Dieser PC“ (Freigabe, Authenticator mit QR, Geräte, Sitzung beenden), Kopplungsdialog mit Zahlenvergleich, Texte en/de/es.
- Probelauf auf dem Mac (ohne Bild): Authenticator einrichten und „Fernsteuerung erlauben“ funktionieren, der Host lauscht und meldet sich per Bonjour. Die Kopplung vom Mac-Client scheiterte an der macOS-Firewall (Verbindung über WLAN sofort zurückgesetzt, über Loopback geht sie). Neues Skript `scripts/run-windows-app-on-mac.sh` signiert die Test-App fest mit dem Team-Zertifikat, damit die Freigabe Builds überdauert (D34).
- Nachtrag: Dieser Mac ist verwaltet; Firewall-Regeln lassen sich weder per `socketfilterfw` noch dauerhaft in den Einstellungen ändern. Eine frühe, unsignierte Testversion steht dort auf „Blockieren“, und die Firewall ordnet ihr auch die fest signierte, umbenannte und an einen anderen Ort kopierte Test-App zu (Log: „Found known filter app … verdict: 2“). Der Mac-Probelauf endet daher vor dem Handshake; das Skript startet die Test-App jetzt als `target/debug/dev/MacRemote Windows Dev.app`. Kopplungstest folgt auf dem Windows-PC.
- Nebenbefunde nur beim Test auf demselben Mac: gleicher Name wie der Mac-Host lässt die Einträge im Client springen; der Client schreibt „am Mac bestätigen“ auch bei einem PC.
- Geprüft: `cargo test --locked` 68 grün, UI-Tests 16 grün, `cargo check` für Windows grün.
- Offen: Kopplung auf dem Mac zu Ende testen (nach Firewall-Freigabe); Test auf Windows 11 (Bild, Eingabe); Zwischenablage/Dateien, Relay-Record, Monitorliste.

## 2026-12-08 – Mac-Name nicht mehr im öffentlichen `host-`-Record (D33)
- Mac schreibt in `host-<MacID>` als `name` nur „Mac“. Der echte Name geht versiegelt im neuen optionalen Umschlagfeld `hostName` mit `pairReveal`/`accepted` der Kopplung, nie mit `denied` (falscher Code erfährt nichts). Kit (`RelayMailbox`) und Windows-Client (`Envelope.host_name`, `ChannelEvent::HostName`) übernehmen ihn; `RemoteClient/` unverändert.
- Abwärtskompatibel: ältere Clients zeigen „Mac“, ältere Macs ohne `hostName` → Name aus dem Record.
- Datenschutzerklärung (de/en/es) Abschnitt 3 angepasst, Version 2 (keine neue Zustimmung, Änderung nur zugunsten der Nutzer). PROTOCOL §6, DECISIONS D33, legal/README Punkt 6, SIGNPATH, WINDOWS nachgezogen.
- Geprüft: Kit 125 Tests (4 neu), `cargo test` grün (1 neu), `cargo check` für Windows, MacHost- und RemoteClient-Build grün. Nicht geprüft: echte Kopplung über iCloud.
- Offen: neuen Mac-Host ausliefern; bis dahin steht der Name des laufenden Macs weiter im Record.

## 2026-12-08 – Review-Befunde behoben (own-review, Zweig seit origin/master)
- STOP D29 zurückgenommen: `release` gibt nur der Nutzer frei, nie ein Agent; kein Agent-Token mit Release-/Admin-Rechten (DECISIONS D29, SIGNPATH.md, Workflow-Kommentar). GitHub-Einstellungen setzt der Nutzer.
- Apple: LAN-Kopplung lässt vor `didPair` nur Kopplungsnachrichten durch (#4); `isOwnWindow` blockiert, wenn die Fensterliste fehlt (#5); Schlüsselbund-Fehler bei neuem Authenticator-Geheimnis und beim Entkoppeln werden gemeldet, nichts geht still verloren (#6, #7); fertige Datei-IDs können nicht erneut angeboten werden (#8); späte ICE-Kandidaten nach dem 3-s-Bündel werden einzeln nachgeschickt (#9); unbekannter freier Speicher lehnt ab (#14); Cf- und Steuerzeichen aus Dateinamen entfernt (#16); Ersatzbildschirm gilt auch für die Eingabe (#21).
- Windows: CloudKit-Antworten ohne gültigen Datensatz sind Fehler, ACCESS_DENIED kein „Taken“, 60-s-Timeout und Sendefehler beenden die Sitzung mit Grund (#10, #11); „Gesendet“ erst nach geleertem Puffer, Abbruch nach dem Senden wird angezeigt (#12); höchstens 4 eingehende Angebote schon in der UI (#13); Speicherprüfung schließt im Fehlerfall und zählt zugesagten Platz (#14); Cf-Zeichen (#16); `cloudkit.json` nur in Debug-Builds, Umgebung nur `development`/`production` (#18); rotierter Token wird gespeichert, 401 einer älteren Anfrage meldet nicht ab (#19); Lesefehler von `state.bin` überschreiben nichts (#20); Klick in den schwarzen Rand sendet nichts (#22); Datei vor offenem Kanal wartet (#23).
- Workflow: Signaturprüfung verlangt exakt CN und O „SignPath Foundation“ plus gültige Kette (#17). WINDOWS.md: Echtheit nur über die Signatur, Prüfsumme nur Unversehrtheit, kein „Trotzdem ausführen“ mehr (#15).
- gitleaks (#2, #3): mit der `.gitleaks.toml` des Zweigs 0 Treffer in 74 Commits; das Review nutzt die Konfiguration von `origin/master`, wo die Datei fehlt.
- Geprüft: Kit-Tests grün (4 neue), MacHost, RemoteClient, MacClient bauen; `cargo test --locked` (45 Tests) und JS-Tests (16) grün.
- Offen: PowerShell-Signaturprüfung nur im nächsten CI-Lauf prüfbar; Review noch einmal laufen lassen; Follow-ups aus dem Review (#33–45) nicht angefasst.

## 2026-12-08 – Mac-Client (M7, D32)
- Neues Ziel `MacClient` (macOS 14, Sandbox), teilt die Quellen von `RemoteClient`; iOS-only nach `RemoteClient/iOS/`, Plattform-Unterschiede in `ClientPlatform.swift`, Statuskarten in `SessionStatusViews.swift`.
- Sitzungsfenster: Video (`RTCMTLNSVideoView`, Seitenverhältnis über `contentRect`), Maus absolut mit Doppel-/Dreifachklick, Rechtsklick, Scrollen in Pixeln, Tastatur mit Mac-Keycodes 1:1, ⌘-Kürzel an den Host, Menü „Tasten“ je Host-Plattform, Monitorwahl, Datei senden (Dialog und Drag & Drop), Zwischenablage-Abgleich (Text/Bild, ohne Echo).
- Akku-Erkennung am MacBook über IOKit für das Energieprofil.
- Geprüft: Mac-Client, iPad-Client, Host bauen; Kit-Tests und Lint grün; App startet, iCloud „ready“, findet den Dev-Host im WLAN, Code-Abfrage auf Deutsch.
- Offen: Koppeln und Sitzung (braucht Authenticator-Code und Bestätigung am Mac), Scrollrichtung prüfen.

## 2026-12-08 – Host-Plattform im Handshake (D32, Phase 1)
- `accepted{platform?}` (`mac`/`windows`), Swift `HostPlatform` als String-Wrapper (unbekannte Werte brechen nichts), Rust `Accepted { platform }`, Testvektoren `accepted-mac`/`accepted-windows`, `PROTOCOL.md`.
- Tastenregel: Host setzt 1:1 um; iPad tauscht für Windows-Hosts ⌘ ↔ ⌃ (`HostKeyMapping`), Sondertastenleiste zeigt dann Strg/Win/Alt. Windows-Client: kein Tausch bei Windows-Host, Tastenmenü mit Alt-Tab, Startmenü, Task-Manager, Win+L.
- Geprüft: Kit 117 Tests, `cargo test`, JS-Tests (10), iPad- und Host-Build grün.
- Offen: Ende-zu-Ende erst mit einem Windows-Host prüfbar.

## 2026-12-08 – Alle Richtungen geplant (D32)
- Wunsch des Nutzers: Mac ↔ Windows, Windows ↔ Windows, Mac ↔ Mac, iOS → alles.
- D32 angelegt, Nicht-Ziel „Windows als Host“ aufgehoben, Meilensteine M7 (Mac-Client), M8 (Windows-Host), M9 (Windows-Dienst, zurückgestellt) in GOALS.md und NEXT_STEPS.md.
- Kein Code geändert.
- Offen: Produktname, Machbarkeit WebRTC-Senden aus WebView2 (Schritt 30).

## 2026-12-08 – Co-Modus am Mac statt schwarzem Vorhang (D31)
- Wunsch des Nutzers: Der schwarze Sichtschutz stört; lieber gemeinsam am Mac arbeiten, nur Hinweis oben rechts.
- Einstellung „Während der Fernsteuerung“: „Gemeinsam arbeiten“ (neu Standard) oder „Bildschirm verdecken“ (bisheriger Sichtschutz). Neuer UserDefaults-Schlüssel `coversScreenD31`, damit der alte Standard (an) nicht mitwandert.
- Im Co-Modus bleibt der Bildschirm sichtbar und bedienbar; das Schild oben rechts (Gerät, Weg, „Trennen“) zeigt die Sitzung; Dimmen erst nach der Ruhezeit ohne lokale Eingabe (bestehender Pfad aus D24).
- Geprüft: Build grün, Dev-Host neu gestartet, Schlüssel ungesetzt → Co-Modus.
- Offen: Sitzung live mit iPad im Co-Modus (Schild, gleichzeitige Maus vor Ort und fern), Einstellungen-Ansicht ansehen, Spanisch prüfen.

## 2026-12-08 – iPhone und iPhone Duo im Simulator geprüft
- Vorbedingungen (Skill `app-resizability`): Startbildschirm vorhanden, iPad alle vier Ausrichtungen, kein `UIRequiresFullScreen`; SwiftUI mit Scene-Lebenszyklus, keine Altlasten (`UIScreen.main`, `interfaceOrientation`, `userInterfaceIdiom`, Safe-Area-Annahmen).
- iPhone Duo (iOS 27.2) zu, halb offen, offen: Zustimmung, Startseite, „Mac hinzufügen“ passen sich an, auch beim Auf-/Zuklappen mit offenem Dialog; keine schwarzen Ränder. Mac im WLAN gefunden.
- Fehler behoben: Zugeklappt (und damit auf schmalen iPhones) wurde der Titel „Mac hinzufügen“ abgeschnitten – Abbrechen ab iOS 26 als System-✕ (`Button(role: .cancel)`), darunter weiter Text.
- Sitzungsansicht nur im Code geprüft (GeometryReader/`bounds`, Auflösung folgt der Größe); live braucht sie eine Kopplung am Mac.
- Offen: Sitzung auf iPhone/Duo mit echtem Mac (Zoom, Griffe, Tastatur beim Auf-/Zuklappen), echtes iPhone, Spanisch/Englisch.

## 2026-12-08 – Review-Funde zu D30/D29 behoben
- Debug-Host mit Hardened Runtime; Restrisiko Debugger (`get-task-allow`) in D30 benannt.
- Sicherheitsprotokoll pro App (`FileSeal.securityLogName`, getestet); Release-ID nur noch in project.yml (`RELEASE_BUNDLE_IDENTIFIER`, Info.plist `MRReleaseBundleIdentifier`). Einmalig gab es beim Umstieg eine falsche Meldung „Sicherheitsprotokoll geändert“ in der Dev-App (Siegel zeigte noch auf die alte gemeinsame Datei) – erwartbar, kein Angriff.
- Name im Finder/Datenschutz kommt aus `PRODUCT_NAME` (Katalog-Einträge entfernt); AGENTS.md mit Dev-Neustartbefehl.
- Windows-Workflow: Tags ohne Signatur brechen immer ab, `publish` nur nach bestandener SignPath-Signaturprüfung; `ALLOW_UNSIGNED_RELEASE` wird nicht mehr gelesen (Variable im Repo kann gelöscht werden). D29 entsprechend.

## 2026-12-08 – iPad: Zoom bleibt unter den Fingern (Pinch + Verschieben)
- Ursache: `setZoom` setzte den Fingerpunkt jedes Frame in die Bildmitte. Außerhalb der Mitte wanderte das Bild dadurch weg vom Finger und schaukelte sich beim seitlichen Bewegen auf. Dazu kämpften Scroll- (2 Finger) und Pinch-Geste ohne klare Entscheidung.
- Jetzt wie in Fotos: Der Mac-Punkt unter den Fingern bleibt beim Zoomen dort, Bewegen der Finger beim Pinchen verschiebt die Ansicht. Geometrie (`contentRect`, `viewportOffset`, `normalized(screenPoint:)`, `setZoom(_:keeping:at:in:)`) liegt im `SessionController`.
- `InputSurface` wird nicht mehr mitskaliert, sondern rechnet Bildschirmpunkte über den Viewport selbst um (kein Verlass mehr auf SwiftUI-Transform in UIKit-Koordinaten). Trackpad- und Scrollwege werden durch den Zoom geteilt (Verhalten wie vorher).
- Zwei Finger entscheiden einmal pro Geste: > 14 pt Bewegung → Scrollen am Mac, > 6 % Abstandsänderung → Zoom. Bis dahin wird nichts gesendet, danach holt das Scrollen ab null auf. Finger kurz abgehoben → Zoom setzt ohne Sprung neu an.
- Geprüft: Build grün; Rechnung per Skript (Anker bei Zoom 3 und 160 pt Seitwärtsbewegung exakt unter den Fingern, an vier Stellen inkl. Ecken). Live im Simulator nicht möglich: beide Simulatoren sind mit dem Dev-Host nicht gekoppelt (Authenticator-Code nötig).
- Offen: Am iPad ausprobieren (Pinch am Rand, Pinch + seitlich ziehen, 2-Finger-Scrollen ohne versehentlichen Zoom).

## 2026-12-08 – Windows-Release v0.1.0 veröffentlicht
- Freigabe der Umgebung `release` auf Wunsch des Nutzers per API erteilt; Run 47877966292 grün.
- https://github.com/tfb74/MacRemote/releases/tag/v0.1.0 mit `MacRemote-0.1.0-Setup.exe`, `MacRemote-0.1.0-Portable.zip`, `SHA256SUMS.txt`; Prüfsummen nach Download bestätigt. Unsigniert.
- SignPath-Foundation-Antrag abgeschickt (Kategorie Productivity, Build-System GitHub Actions, Reputation ehrlich als neues Projekt); Code of Conduct und Datenverarbeitung vom Nutzer bestätigt.
- Offen: Antwort von SignPath abwarten, danach Schritte 4–6 in docs/SIGNPATH.md; Mac-Name im `host-`-Record, unsigniertes Uninstaller.

## 2026-12-08 – Debug-Host als eigene App, Release notarisiert (D30)
- Debug-Host heißt jetzt „MacRemote Host Dev“ (`com.felixbaumann.macremote.host.dev`), damit Bildschirmaufnahme/Bedienungshilfen der Release-App über Updates stabil bleiben (D30). Build läuft, Relay „ready“.
- Xcode-Account eingerichtet; neue Program License Agreement akzeptiert (Nutzer). Developer-ID-Export schlug zuerst mit 403 „agreement missing“ fehl, ging nach einigen Minuten durch (Verzögerung bei Apple, Vertrag für gebührenpflichtige Apps nicht nötig).
- Release 0.1.0 (Build 202612080727) notarisiert, gestapelt, Gatekeeper „Notarized Developer ID“, Push production; installiert nach `/Applications/MacRemote Host.app` (nicht gestartet).
- Offen: Freigaben für die Dev-App erteilen, iPad mit der Dev-App neu koppeln; Release-Freigaben einmalig erteilen, danach sollten sie über Updates halten (prüfen beim nächsten Update).

## 2026-12-07 – Repo öffentlich, Release-Workflow gehärtet, erstes Windows-Release v0.1.0 (D29)
- Drei Review-Runden (Opus, Security; Codex nicht verfügbar), alle Funde behoben:
  - Workflow in Jobs geteilt: build → sign-exe → package → sign-setup → finish → publish. SignPath-Token nur in der Umgebung `signing` (nur `m2-cloudkit` und `v*`-Tags), in Jobs ohne Projektcode. Veröffentlichen nur über Umgebung `release` mit Freigabe durch den Nutzer; Ruleset „Release tags“ (nur Admins).
  - Kein Cache; Runner `windows-2025`, Rust 1.100.1, Node 22.23.5, tauri-cli 2.13.0 fest. Tag muss auf dem Standardzweig liegen; Tag ohne Signatur nur mit `ALLOW_UNSIGNED_RELEASE`.
  - Setup mit `--no-binary-patching` aus der fertigen Exe (lokal geprüft: Exe im Setup byte-gleich); `finish` prüft Hash und Signatur (SignPath Foundation). Keine `WebView2Loader.dll` neben der Exe (MSVC bindet sie ein).
  - Nutzungsbedingungen Version 2 (7. Dezember 2026), Zustimmung auf allen Clients neu (`LegalConsent.currentVersion`, `CONSENT_VERSION` = 2). `LICENSE` reiner MIT-Text, Hinweis zum Namen in README und Ziffer 3.
  - `docs/WINDOWS.md`: Token ist öffentlich, Schutz über Security Roles, Austausch beschrieben.
- CI-Fehler auf Windows: `tests/permissions.rs` nutzte `tauri://localhost`; unter Windows ist der eigene Ursprung `http://tauri.localhost`. Behoben, Lauf grün.
- GitHub: Repo öffentlich (Lizenz erkannt: MIT), Secret `MACREMOTE_CK_API_TOKEN`, Variablen `MACREMOTE_CK_ENVIRONMENT=development`, `ALLOW_UNSIGNED_RELEASE=true`, Umgebungen `signing`/`release`, Ruleset. Tag `v0.1.0` gepusht.
- Checkliste für den SignPath-Antrag: `docs/SIGNPATH.md`.
- Offen: SignPath-Antrag (Nutzer); Mac-Name im öffentlichen `host-`-Record vor dem ersten signierten Release; NSIS-Uninstaller bleibt unsigniert.

## 2026-12-07 – Open Source (MIT) und Windows-Signatur über SignPath vorbereitet (D29)
- `LICENSE` (MIT), `README.md` mit Beschreibung und „Code signing policy“ (wie SignPath Foundation verlangt). Nutzungsbedingungen Ziffer 3 (de/en/es) verweisen jetzt auf die MIT-Lizenz statt Veränderung und Rückentwicklung zu verbieten.
- `.github/workflows/windows-release.yml`: baut auf `windows-2025` (MSVC), Tests, Exe → SignPath → Setup → SignPath → portable ZIP, Prüfsummen; Tag `v<Version>` erzeugt das Release. Ohne SignPath-Einstellungen unsigniert. Actions per Commit-SHA gepinnt, `actionlint` sauber.
- Vor dem Veröffentlichen geprüft: gitleaks über die ganze Historie (63 Commits) ohne Fund; Commits nur mit privater Adresse.
- Offen: SignPath-Antrag (Nutzer), danach Secret/Variable für SignPath setzen und Release neu bauen.

## 2026-12-07 – CloudKit-API-Token angelegt, Apple-ID-Anmeldung getestet
- Token „Windows“ im Container `iCloud.com.felixbaumann.macremote`, Umgebung Development, Callback `https://macremote.invalid/callback`. Sicherheitsrollen geprüft (_world lesen, _icloud anlegen, _creator schreiben).
- Token liegt beim Nutzer (Passwortmanager) und lokal in der ignorierten `target/debug/data/cloudkit.json`; nie im Repo.
- Windows-Client als macOS-Debug-Build (portabel) gestartet: LAN-Suche findet den Mac, Anmeldung mit Apple-ID klappt („Angemeldet“).
- Kopplung übers Internet gegen den Debug-Host klappt („über iCloud gekoppelt“). Die anschließende Sitzung lief übers WLAN, weil der Client den Mac dort fand.
- Neu: Debug-Builds des Windows-Clients nehmen mit `MACREMOTE_FORCE_RELAY=1` immer den Relay-Weg (`lib.rs`, nur `debug_assertions`).
- Offen: Sitzung übers Relay im Mac-Log belegen; vor Release Schema nach Production deployen und Production-Token anlegen.

## 2026-12-05 – Zweites Review vor dem Push, alle FIX-Punkte und Follow-ups bearbeitet
- Review (Opus, Security; Codex lokal nicht verfügbar): 1 STOP, 10 FIX, 9 SIGN-OFF, 9 FOLLOW-UP. Nicht gepusht.
- STOP `PeerSession`: Der Kanal sagt jetzt selbst, ob er Kandidaten bündelt (`SignalingChannel.bundlesCandidates`, Relay: ja). `PeerSession` hat keinen Parameter mehr dafür; neue Signaling-Wege brauchen keine Änderung daran (D11 ergänzt).
- FIX:
  - gitleaks: Ausnahmen hängen jetzt an der Regel `generic-api-key`, mit Pfad UND Zeile. Ein globales `paths` hätte die ganze Datei übersprungen (gitleaks 8.30 ignoriert dort `condition`). Geprüft: Zweig sauber; ein neuer Token in der Vektordatei und dieselben Werte in einer anderen Datei werden gefunden.
  - Windows-Anmeldefenster: lädt nur https-Seiten von Apple, nimmt das Token nur von `https://macremote.invalid/…` (`signin.rs`, 3 Tests). App-Befehle brauchen eine Berechtigung (`build.rs`), die nur das Hauptfenster hat. Test `tests/permissions.rs` ruft einen Befehl aus beiden Fenstern; er schlägt fehl, wenn alle Fenster Zugriff bekommen.
  - Mac: Entscheidungen zu hello, Koppeln (Reihenfolge der Schritte) und Grenzen für wartende Verbindungen liegen in `MacRemoteKit/Host/HostAuthorization.swift`, 15 Tests. `HostController` führt nur noch aus.
  - `PeerStore`: Neue Identität oder neues Authenticator-Geheimnis nur bei „nicht gefunden“. Andere Schlüsselbund-Fehler überschreiben nie etwas; die Identität wird einmal pro Lauf geladen, LAN und Relay nutzen dieselbe. 7 Tests mit nachgebautem Schlüsselbund.
  - Eigene Fenster (D27): geprüft werden alle sichtbaren Fenster von MacRemote unter dem Punkt, nicht nur das oberste. Ein durchklickbares Overlay einer anderen App hebelt das nicht mehr aus (3 Tests).
  - Kopplungsdialog über iCloud: wird nach dem Abruf entschieden, der Abruf-Timer läuft in den Common Modes. Signaling laufender Sitzungen steht während des Dialogs nicht mehr.
  - Windows, Dateien vom Mac: höchstens 128 MB warten auf die Platte, sonst bricht die Übertragung ab; wartende Teile gehen gesammelt (bis 8 MB) an Rust. Ein wiederholtes Angebot lässt die laufende Übertragung in Ruhe. 4 Node-Tests.
  - Release: `tauri-cli` 2.13.0 fest, `cargo test`/`build` mit `--locked`.
- Follow-ups:
  - Windows: Relay-Kopplung endet sauber (`end_pairing`), schnelles Abrufen hört dann auf.
  - Windows: Explorer bekommt `/select,"<Pfad>"` als ein Argument; Kommas im Namen trennen nichts mehr.
  - Mac: Bilder aus der Zwischenablage des Geräts nur, wenn sie echte PNGs sind.
  - Mac: Koppeln ist nach falschen Codes gesperrt → Einstellungen zeigen das mit „Jetzt entsperren“ (nur lokal bedienbar).
  - Mac: Sicherheitsprotokoll mit Prüfsumme im Schlüsselbund. Wurde die Datei außerhalb geändert oder gelöscht, gibt es einen Eintrag und eine Mitteilung.
  - Kommentar in `ScreenCapturer` und Kontoangabe im QR-Code (`PROTOCOL.md`) korrigiert.
- Nicht gemacht, Entscheidung nötig: Mac-Name im öffentlichen `host-`Record (nur mit Protokolländerung zu ändern, steht in der Datenschutzerklärung) und Authenticode-Signatur (Zertifikat kostet).
- Tests: Kit 112, Rust 31 (inkl. Berechtigungstest), Node 10, alle grün. MacHost und RemoteClient bauen, Windows-Check fehlerfrei. Texte de/es im Katalog.

## 2026-12-04 – Review-Funde behoben (own-review des Zweigs seit origin/master)
- Review: Opus und Security-Reviewer, Codex nicht verfügbar. Ergebnis: 1 STOP, 6 FIX, 8 SIGN-OFF, 10 FOLLOW-UP. Die 6 FIX-Punkte sind behoben:
  - **Mark-of-the-Web**: Dateien vom Mac bekommen `Zone.Identifier` (ZoneId=3), bevor sie in Downloads auftauchen. Geht das nicht (FAT/exFAT), wird die Datei verworfen (`files.rs`).
  - **Tokens in Fehlertexten**: reqwest-Fehler ohne URL. Die URL trägt `ckAPIToken` und `ckWebAuthToken` (`relay.rs`).
  - **Alte Relay-Nachrichten**: Was älter als 120 s ist, wird nicht zugestellt, wie im Swift-Mailbox (`relay.rs`).
  - **Passwörter in der Zwischenablage**: Formate, die Passwort-Manager unter Windows setzen, werden erkannt. Solcher Inhalt geht nie an den Mac, auch später nicht (`clipboard.rs`, D22).
  - **Unlesbare `state.bin`**: wird beiseitegelegt statt überschrieben (`store.rs`).
  - **gitleaks**: `.gitleaks.toml` nimmt die Testvektoren und die `typealias Key`-Zeilen aus. Geprüft: Dieselben Werte an anderer Stelle und ein echter Token in den Testdateien werden weiter gefunden.
- 5 neue Rust-Tests, `cargo test` grün. Windows-Check, auch der Testcode, fehlerfrei. Der Test für die Markierung läuft nur unter Windows.
- Offen: STOP zum eingebauten CloudKit-API-Token (Entscheidung Nutzer), die SIGN-OFFs, die FOLLOW-UPs. `.gitleaks.toml` ist neu und braucht selbst eine Freigabe; sie wirkt im Review erst, wenn sie auf der Basis liegt.

## 2026-12-04 – Windows-Client gebaut (M6, Aufgaben 18–23)
- `WindowsClient/` (Tauri 2):
  - Rust: Protokoll, Handshake, Frames, Relay-Krypto, Bonjour, Kopplung mit Zahlenvergleich, Relay über CloudKit Web Services, Speicher mit DPAPI, Dateien mit den Grenzen aus D27, Zwischenablage (Text und Bild), Wake-on-LAN, Hook für Windows-Taste und Alt+Tab.
  - Oberfläche (`ui/`): Zustimmung, Mac-Liste, Koppeln (WLAN und Internet), iCloud-Anmeldung, Einstellungen; Sitzung mit WebRTC, Maus inklusive Doppelklick, Mausrad, Tastatur (Strg↔⌘, AltGr als Text), Monitore, Dateien per Drag-and-drop, Vollbild. Sprachen en/de/es.
- Tests:
  - `cargo test`: 10 Vektor-Tests und 4 Tests gegen einen Test-Mac, darunter falscher Host, falsches Commitment, unerlaubte Signale.
  - `node --test`: Nachrichten und Tastentabelle gegen die Vektoren, SHA-256.
  - Oberfläche im Browser mit nachgebauter Tauri-Schnittstelle angesehen (`ui/tests/preview.html`). Gefunden und behoben: Return im Code-Dialog schickte nichts ab.
- Build:
  - `scripts/release-windows.sh` liefert `build/release/windows/` mit Setup (2,2 MB), portablem ZIP (2,8 MB) und Prüfsummen.
  - Fund: Homebrew-`makensis` 3.13 stürzt ohne gesetzte Locale mit `bad_alloc` ab. Das Skript setzt deshalb `LC_ALL=en_US.UTF-8`.
- Doppelklick braucht keine Änderung am Mac: Das Protokoll hat schon `click(button, count)`.
- `docs/WINDOWS.md`: Installation, SmartScreen, Bedienung, Entwickler-Infos, CloudKit-Einrichtung, Ereignisse.
- Offen:
  - Ende-zu-Ende gegen den echten Host (Code und Bestätigung vom Nutzer).
  - Test auf dem Windows-11-PC.
  - CloudKit-API-Token anlegen und Internet-Weg prüfen.
  - ISO-Taste und `^` auf deutscher PC-Tastatur prüfen.
  - Rechtstexte um Windows ergänzen.

## 2026-12-04 – Protokoll-Beschreibung und Testvektoren (M6, Aufgabe 17)
- `docs/PROTOCOL.md`: Identitäten, Bonjour, TCP-Frames, LAN-Handshake, JSON-Regeln, Anmeldung/Token, Koppeln (WLAN und Relay), DataChannels, Dateikanal, CloudKit-Records, TOTP.
- `Packages/MacRemoteKit/TestVectors/protocol-v1.json` aus festen Schlüsseln (SHA-256 von Labels), erzeugt und geprüft von `ProtocolVectorTests`. Dafür im Kit nur interne Einstiege für feste Ephemeral-Schlüssel und feste Relay-Nonces, `PairPayload` intern statt privat. Kein Verhalten geändert.
- Fund: Swifts `JSONEncoder` schreibt die Schlüssel nicht in fester Reihenfolge (zwei Läufe, zwei Byte-Folgen). Die Vektoren halten versiegelte Klartexte deshalb als feste Bytes. PROTOCOL.md schreibt vor, JSON immer zu parsen.
- Gegenprobe: unabhängiges Python-Skript (nur `cryptography`, nur nach PROTOCOL.md) kommt auf alle Werte, 31 Prüfungen.
- 86 Tests grün, Mac- und iPad-Build ok.
- Entscheidung Nutzer: Internet für Windows über Apple-ID (CloudKit Web Services), kein Cloudflare. Auf dem PC wird nichts zusätzlich installiert. Test-PC mit Windows 11 ist vorhanden. D28 und NEXT_STEPS 25 ergänzt.
- Offen: API-Token in der CloudKit Console (Nutzer, erst bei Aufgabe 25).

## 2026-12-04 – Windows-Client geplant (D28, M6)
- Nutzer möchte von Windows auf den Mac. Plan: Tauri-Client, Mac-Host bleibt unverändert, Protokolle werden mit Testvektoren nachgebaut.
- Vertrieb nach Wunsch: portable ZIP und Setup ohne Adminrechte, beide ohne Pflicht-Signatur (SmartScreen-Hinweis einmal pro Version); Schlüssel per DPAPI, auf neuem PC neu koppeln.
- GOALS: Windows als Client aus den Nicht-Zielen genommen, M6 angelegt; Aufgaben 17–26 in NEXT_STEPS.
- Offen: Internet-Weg (CloudKit Web Services mit Apple-ID oder Cloudflare Worker); Windows-Rechner/VM für Tests.

## 2026-11-21 – Zwei-Finger-Scrollen setzt den Zeiger
- iPad, Direkt-Modus: Beim Start einer Zwei-Finger-Wischgeste springt der Mac-Zeiger einmal an die Stelle, an der die Finger aufgesetzt wurden (Mittelpunkt). Danach bleibt er stehen, gescrollt wird das Fenster darunter. Trackpad-Modus unverändert (Zeiger bleibt, wo er ist).
- iPad-Build ok. Offen: am echten iPad testen.

## 2026-11-01 – Versionsanzeige in beiden Apps
- Mac: Version + Build oben rechts im Menüleisten-Fenster (neben „MacRemote“), markierbar. iPad: (i)-Knopf links oben, Menü zeigt „Version 0.1.0 (1)“ – im Simulator geprüft. Gemeinsamer Helfer `AppVersion` im Kit; Texte de/es im Katalog (es `needs_review`).
- Fehler behoben: xcodegen schrieb fest `1.0 (1)` in beide Info.plists, `MARKETING_VERSION` und die Build-Nummer der Release-Skripte kamen nie an (bisherige DMG/TestFlight-Builds hatten alle Build 1). Jetzt `$(MARKETING_VERSION)`/`$(CURRENT_PROJECT_VERSION)` in `project.yml`.
- Beide Builds ok. Offen: Mac-Menü nicht per Screenshot geprüft (Menüleisten-Agent); nächster TestFlight-Upload trägt nun Version 0.1.0 statt 1.0 – falls App Store Connect schon 1.0 kennt, `MARKETING_VERSION` anpassen.

## 2026-11-01 – Härtung vor der Veröffentlichung (D27)
- Angreifer-Review (Opus + Codex): kein Zugang von außen ohne Freigabe + Code. Gefunden: Sichtschutz/Schild verbargen die Sitzung vor dem Menschen am Mac, eingelassener Helfer konnte TOTP-Geheimnis lesen/Code abschalten/heimlich koppeln, Kopplung per Return, Absturz durch riesige Sequenznummer, Protokoll-Anzeige fehlte (mein Fehler aus D22), iCloud-Missbrauch.
- Umgesetzt: siehe D27. Dazu die kleinen Punkte (Code-Sperre persistent, ICE-Server geprüft, TURN 8 h, Quarantäne, Aufräumen, Release-Prüfung, Online-Status, gleiche Mac-Namen).
- Review der Änderungen fand: Fenster-Prüfung wirkungslos (Zeiger-Fenster und Dock liegen zuoberst), Schild verschiebbar, Absturz durch kaputte TURN-URL, Release-Skript brach immer ab (SIGPIPE, plutil-Pfade) → behoben, Fenster-Prüfung live am Mac verifiziert, Skript-Prüfungen gegen den Debug-Build getestet.
- 85 Tests grün (neu: `HardeningTests`, Cursor-Grenzen), beide Builds ok.
- Offen: auf echtem Mac + iPad testen (Klick vom iPad in MacRemote-Einstellungen → Hinweis; Schild klickbar trotz iPad-Maus; Kopplungsdialog über dem Sichtschutz, Return bricht ab); CloudKit-Rollen und Telemetrie in der Console (Nutzer).

## 2026-11-01 – Rechtstexte und Zustimmung (D26)
- Entwürfe Nutzungsbedingungen + Datenschutzerklärung (de/en/es) im Kit, Impressum-Entwurf und Prüfliste in `docs/legal/`. Platzhalter für Anschrift und E-Mail.
- iPad: Zustimmung als Vollbild beim ersten Start, Menü „Mehr“ (Sprache, beide Texte) – im Simulator geprüft. Darstellung: nur Inline-Markdown, sonst verschwinden die Abschnittsnummern.
- Mac: Zustimmung im Willkommensfenster (per Screenshot geprüft), Host lehnt vorher Verbindungen ab (im Log geprüft: „terms not accepted yet“), Links in Einstellungen › Allgemein › Rechtliches. Klick auf „Zustimmen“ und die Fenstergröße danach nicht getestet (Menüleisten-App nicht steuerbar).
- Offen: Platzhalter füllen, anwaltliche Prüfung, Datenschutzerklärung als Webseite für App Store Connect.

## 2026-11-01 – Sprachumschalter (D25)
- Mac: Einstellungen › Allgemein › Sprache, mit Frage „Jetzt neu starten“. Neue Texte in de/es (es als `needs_review`). Build ok; gebaute Bundles enthalten die Übersetzungen, Neustart-Wartelogik einzeln geprüft. Picker selbst nicht angeklickt (Host ist ein Menüleisten-Agent, für die Computersteuerung nicht erreichbar).
- iPad: Globus-Knopf links oben öffnet die Einstellungen; MacRemote › Sprache vorhanden und funktioniert. Im Simulator landet ein Kaltstart von Einstellungen auf „Allgemein“ – auf dem echten iPad prüfen.

## 2026-11-01 – Neue App-Icons, gestaltetes DMG
- Icons als Paar (`scripts/make-icon.swift host|client`): Mac = Monitor mit Cursor und Funkwellen (macOS-Kachel mit Schatten), iPad = iPad mit Mini-Mac und Cursor (randlos, ohne Alphakanal wegen App Store).
- DMG über `scripts/make-dmg.sh` (von `release-mac.sh` aufgerufen): Hintergrund mit Pfeil und Hinweis (`make-dmg-background.swift`, @1x/@2x), Volume-Icon, festes Finder-Layout. Finder löscht `.VolumeIcon.icns` beim Layout, darum wird das Icon danach gesetzt. Mit der Debug-App getestet, Release-Lauf steht aus.
- Der Finder-Schritt braucht beim ersten Lauf die Automation-Freigabe (Terminal → Finder).

## 2026-10-30 – iOS-Build in App Store Connect
- Xcode 27.1 (27A9275) nach `/Applications/Xcode-27.1.app` installiert, `release-ios.sh` kann per `XCODE=…` damit bauen.
- Build 202610301744 hochgeladen („Uploaded RemoteClient“), erscheint nach Apples Verarbeitung in TestFlight.
- Offen: Lizenzvertrag (Account Holder) akzeptieren, Metadaten/Screenshots/Datenschutz, Review. Mac-DMG neu gebaut aus 36566d7 (inkl. Datenschutz-Vorhang D24): `build/release/mac/MacRemote-Host-1.0-202610301747.dmg`, notarisiert und gestapelt.

## 2026-10-30 – Sichtschutz am Mac, Dimmen ohne Sichtschutz (D24)
- Einstellung „Bildschirm am Mac während der Fernsteuerung verdecken“ (Sicherheit, Standard an): schwarzer Vorhang mit Hinweis über allen Bildschirmen, Schild mit „Trennen“ darüber, eingebauter Bildschirm auf minimale Helligkeit; das iPad sieht den Bildschirm normal.
- Ohne Sichtschutz: Dimmen auf Minimum nach der Ruhezeit aus den Energieeinstellungen ohne lokale Eingabe (hier 10 min), lokale Eingabe stellt zurück.
- Fehler behoben: Das seit heute unsichtbare Schild konnte Fern-Klicks oben rechts abfangen (blind „Trennen“). Fern-Ereignisse sind jetzt markiert, das Schild lässt sie durch.
- Tests grün, beide Builds ok, Host neu gestartet. Vom Nutzer mit dem iPad geprüft: „sieht gut aus“. Noch nicht eigens geprüft: Dimmen nach Ruhezeit ohne Sichtschutz, Klick durch das Schild.

## 2026-10-30 – Erster Release-Lauf
- Mac-Host notarisiert (Cloud-Signierung über den Xcode-Account, `destination=upload`), gestapelt, `spctl`: „Notarized Developer ID“, DMG in `build/release/mac/`. Push production, CloudKit Production.
- iOS: App-Eintrag „MacRemote – Mac-Fernsteuerung“ in App Store Connect angelegt („MacRemote“ war vergeben), SKU `macremote-ios`. App-Icon für beide Apps ergänzt (`scripts/make-icon.swift`), PATH-Fix gegen MacPorts-rsync.
- Blocker: Upload abgelehnt – „Unsupported SDK or Xcode version“. Installiert ist Xcode 27.2 (27B52) aus dem App Store; Apple listet bisher nur 27.2 RC (27B48) und 27.1. Außerdem muss der Account Holder den aktualisierten Lizenzvertrag in developer.apple.com akzeptieren, bevor eingereicht werden kann.

## 2026-10-30 – Hinweis „Ferngesteuert von …“ nicht mehr im iPad-Bild
- Wunsch des Nutzers: Das Hinweis-Fenster am Mac (D22) erschien im Stream auch auf dem iPad – doppelt. Jetzt nimmt die Bildschirmaufnahme das Fenster aus (`SCContentFilter … excludingWindows`, zusätzlich `sharingType = .none`); am Mac bleibt es sichtbar.
- Vom Nutzer am iPad bestätigt: Hinweis erscheint dort nicht mehr.

## 2026-10-30 – Sprachen am Gerät geprüft
- Nutzer hat die Oberflächen in den neuen Sprachen am Gerät angesehen: „ist gut“. Englisch/Deutsch freigegeben, keine abgeschnittenen Texte gemeldet. Offen bleibt nur die Spanisch-Prüfung durch einen Muttersprachler vor dem App Store.

## 2026-10-30 – Sprachen Deutsch, Englisch, Spanisch (D23, T0–T12)
- Beide Apps und das Kit: Englisch im Code, Deutsch wortgetreu und spanischer Entwurf in String Catalogs (Mac 106, iPad 111 Texte, Kit mit Ablehnungsgründen/Hinweisen und Plural). Kein deutsches Literal mehr im Code (Ausnahmeliste leer).
- Meldungen vom Mac (Ablehnung, Aufnahme-Hinweis, „Datei liegt am Mac“) kommen mit Schlüssel und erscheinen in der iPad-Sprache; ältere Gegenstellen sehen weiter den Mac-Text (Legacy-Decoder-Tests).
- Einstellungen ohne Logik an deutschem Text (`TurnStatus`), Prozent/Zahlen per FormatStyle, Empfangsordner iPad jetzt „MacRemote“ („Vom Mac“ bleibt).
- T11: Sperr-Banner bricht auf schmalen Bildschirmen um; Export-Abgleich findet keine fehlenden Texte, läuft stabil (App-Namen in `InfoPlist.xcstrings` als „nicht übersetzen“).
- Tests: alle Kit-Suites grün (75 + Katalog-Tests), beide Builds ok.
- Offen: Sichtprüfung in Spanisch/Englisch auf Mac, iPad, iPhone (Simulator-Liste hier kaputt, Screenshots nicht möglich); Freigabe Englisch/Deutsch durch den Nutzer; Spanisch durch Muttersprachler vor dem App Store; bekannte Layout-Risiken: Einstellungs-Footer (480 pt), Menü-Knopfzeile (300 pt), Willkommensfenster, Karten mit 320 pt.

## 2026-10-30 – Restliche Security-Punkte (D22, Nachträge)
- Host: Scroll-/Klickwerte begrenzt (Absturz bei `1e300` weg), Tasten/Maustasten beim Sitzungsende gelöst, max. 2 offene WLAN-Verbindungen pro Adresse.
- Dateien: Angebote über 20 GB, Zwischenablage über 50 MB, mehr als 4 gleichzeitig oder ohne Platz werden abgelehnt (Absender bricht ab); mehr Daten als angekündigt → verworfen.
- Zwischenablage: Passwort-Manager-Inhalte bleiben am Mac; auf dem iPad nur lokal (kein Handoff) und 10 min gültig.
- Relay: hängt nicht mehr an fehlenden Nachrichten (Lücke nach 10 s übersprungen, Kopf-Datensatz zum Aufholen), belegte Nummern und Kopplungsplätze werden erkannt (vorher als Erfolg gewertet).
- iCloud ohne Code: iPad merkt sich, wenn der Mac keinen Code verlangt, und fragt dann nicht mehr; „Ohne Code versuchen“ im Code-Feld.
- Review fand Logikfehler (Kopf-Sprung konnte frische Nachrichten überspringen, Lücken-Timer pro Kanal statt pro Nummer, Linksklick blieb bei Rechtsklick-Überlappung hängen, Speicherprüfung ignorierte laufende Übertragungen) → Empfangsreihenfolge als testbare `StreamCursor`, Rest behoben.
- 59 Tests grün, beide Builds ok.
- Offen: neuer Record-Typ `Head` vor dem Release ins CloudKit-Production-Schema; Test auf echten Geräten.

## 2026-10-30 – Lokalisierung T3/T4: Protokoll-Schlüssel (D23)
- T3: `Protocol/RemoteText.swift` (`DenialReason`, `HostNotice`, tolerantes flaches `Codable`, `displayText(fallback:)`); `SignalMessage.denied(reason:key:)`, `ControlMessage.notice/.info(_:key:)` mit optionalem Schlüssel (kein neuer Case). Tests belegen beide Richtungen: Altformat-JSON decodiert mit `key == nil`, test-lokale Legacy-Enums lesen neue Nachrichten, `key == nil` wird nicht geschrieben; LAN-Loopback überträgt `.denied` mit Schlüssel. 11 Gründe + 3 Hinweise im Kit-Katalog (de wortgleich, es `needs_review`, Plural für Minuten).
- T4: Mac sendet Text (Mac-Sprache) plus Schlüssel (`refuse`, `checkCode`, Pairing, Sitzung abgelaufen, Aufnahme-Hinweise, Datei-Info); iPad zeigt `key.displayText(fallback:)`; `onPairRequest` → `DenialReason?`, `PairingError.denied(DenialReason?, fallback:)`; übrige Kit-Texte (`PairingError`, `TurnError`, `FileTransfer`, Ersatzname „File“, `deviceName = "Device"`) im Katalog. `RelayMailbox.swift`/`FileTransfer.swift` von der Ausnahmeliste.
- Geprüft: `swift test` 67 Tests grün, MacHost- und RemoteClient-Build ok.
- Offen: Ende-zu-Ende (Mac Deutsch, Simulator `-AppleLanguages (es)`, falscher Code) nicht ausgeführt (Simulator-Liste kaputt). Test-Hinweis: der Testrechner läuft auf Deutsch, Sprachtests laden daher die `*.lproj` direkt.

## 2026-10-30 – Lokalisierung T2: Katalog-Prüfung als Test (D23)
- Neu: Test-Target `LocalizationTests` im Kit (ohne Abhängigkeiten), `CatalogTests`: alle `*.xcstrings` (MacHost, RemoteClient, Kit) – `sourceLanguage == en`, de/es vorhanden und nicht leer (inkl. Plural-/Device-Varianten), kein `new`/`stale`, gleiche Formatplatzhalter; Info-Ausgabe der `needs_review`-Zahl je Sprache (aktuell de 0, es 3). `testNoGermanLiteralsInSources`: verbietet `äöüÄÖÜß„` in String-Literalen (ohne `Log.`-Zeilen und Kommentare), mit Ausnahmeliste (11 Dateien: AuthenticatorSetupView, HostController, SessionIndicator, SettingsView, WelcomeWindow, RelayMailbox, FileTransfer, GestureHelpView, RemoteClientApp, SessionController, SessionView); veraltete Einträge in der Liste lassen den Test fehlschlagen. Dazu ein Selbsttest des Lint-Scanners.
- Gegenproben (temporär, zurückgenommen): fehlendes `es`, abweichender Platzhalter, Zustand `new`, Umlaut-Literal in `MacHostApp.swift`, überflüssiger Listeneintrag – jeweils rot.
- Befund `xcodebuild -exportLocalizations -project MacRemote.xcodeproj -localizationPath <dir> -exportLanguage de -exportLanguage es`: **schreibt die Quell-`.xcstrings` in-place um** (Spike c ergänzt: der Export synchronisiert, der Build nicht). Alle in Code gefundenen Schlüssel (alle deutschen Literale als Keys, leer, ohne Übersetzung) landen in den App-Katalogen, `InfoPlist.xcstrings` bekommt `CFBundleDisplayName`/`CFBundleName` mit Zustand `new`, die Dateien werden neu formatiert. Das ist der Sync-Schritt; Ergebnis per `git diff` prüfen, Schlüssel übersetzen (oder `shouldTranslate: false`), `swift test`. Der Kit-Katalog blieb unverändert (SwiftPM-Ziel, ohne Code-Extraktion). Die Test-Läufe haben die Kataloge zurückgesetzt, nichts davon ist eingecheckt.
- Helfer: `tools/sync-localizations.sh` (xcodegen + Export nach `build/loc`).
- Offen: Kit-Schlüssel müssen weiter von Hand in den Kit-Katalog.

## 2026-10-30 – Lokalisierung T1: Infrastruktur und Spike (D23)
- Umgesetzt: `project.yml` (`developmentLanguage: en`, `SWIFT_EMIT_LOC_STRINGS`, `LOCALIZATION_PREFERS_STRING_CATALOGS`, `NSLocalNetworkUsageDescription` englisch), `InfoPlist.xcstrings` und leere `Localizable.xcstrings` in `MacHost/` und `RemoteClient/` (en/de/es, es `needs_review`), Kit mit `defaultLocalization: "en"`, `Resources/Localizable.xcstrings` und erstem Eintrag „No iCloud account signed in." (in `RelayMailbox.setUp`), `KitLocalization.bundle` (intern, für Tests).
- Spike (a): XcodeGen 2.45.4 leitet `knownRegions` aus den `.xcstrings` ab: `(Base, de, en, es)` – kein Nachpatchen nötig.
- Spike (b): `swift test` kompiliert `.xcstrings` im Paket auf der Kommandozeile (`Bundle.module` enthält `de.lproj`/`en.lproj`/`es.lproj`) – kein `.lproj`-Fallback nötig.
- Spike (c): `xcodebuild build` schreibt neue Schlüssel **nicht** in die Quell-Kataloge zurück (die Kataloge blieben nach dem Build unverändert). Schlüssel kommen daher per Hand/Skript in die Kataloge; Kontrolle über T2-Tests, `-exportLocalizations` und `-NSShowNonLocalizedStrings` (T11).
- Geprüft: `swift test` 52 Tests grün (neu `RemoteTextTests.testModuleBundleLocalizations`, vorher rot), `xcodegen generate`, MacHost- und RemoteClient-Build (`generic/platform=iOS`, ohne Signierung) ok; beide Bundles enthalten `de.lproj`/`en.lproj`/`es.lproj` mit `InfoPlist.strings`.
- Offen: Simulator-Prüfung des Local-Network-Dialogs auf Spanisch (Simulator-Liste kaputt, nicht geprüft).

## 2026-10-30 – Fernzugriff sichtbar, Sperre respektiert, Wake-Daten geprüft (D22)
- Review des neuen Codes (wach halten, Wake-on-LAN, Sperrbildschirm): kein Zugriff ohne Anmeldung, aber eine Sitzung hielt den Bildschirm dauerhaft wach (Mac sperrte nie), Wake-Daten waren pro Name gespeichert und ungeprüft, MAC/IP gingen auch über iCloud raus.
- Umgesetzt: Schild „Ferngesteuert von …“ mit „Trennen“, Mitteilungen bei Sitzung/Kopplung/Code-Sperre, Protokoll in den Einstellungen; Display nur noch per Eingabe-Aktivität wach; „Code bei jeder Verbindung“ im Schlüsselbund; Wake-Daten nur im WLAN, pro Mac-ID, geprüft, beim Entkoppeln gelöscht.
- 51 Tests grün, beide Builds ok. Hardened Runtime bleibt wie in D21 nur im Release.
- Offen: am echten Mac prüfen – Schild erscheint und „Trennen“ wirkt, Mitteilungs-Erlaubnis wird beim ersten Start abgefragt, Mac sperrt bei untätiger Sitzung.

## 2026-10-30 – Release-Weg eingerichtet (D21)
- `project.yml`: Hardened Runtime im Release-Build des Hosts, `ITSAppUsesNonExemptEncryption = false` im iOS-Client.
- Neu: `scripts/release-mac.sh` (Developer ID, Notarisierung, DMG), `scripts/release-ios.sh` (Upload zu App Store Connect), ExportOptions für beide, `docs/RELEASE.md`.
- Geprüft: Release-Archiv des Hosts gebaut, Signatur `flags=0x10000(runtime)`, `codesign --verify --deep --strict` ok, WebRTC.framework mit Team 87G432SJNY signiert.
- Offen: Im Schlüsselbund gibt es noch kein Developer-ID-Zertifikat → Export, Notarisierung und DMG ungetestet. Release-Build mit Hardened Runtime noch nicht gestartet (Debug-Host läuft parallel mit gleicher Bundle-ID). iOS-Archiv/Upload braucht den App-Eintrag in App Store Connect.

## 2026-10-30 – Security-Härtung nach Review (D20), Branch `security-hardening`
- Review (Opus + Codex + Decider) fand 11 Punkte zum Beheben, u. a.: WLAN-Zugriff per abgehörter Geräte-ID ohne Code, falscher Bonjour-Mac fischt Code ab, Kopplung nur mit Code, TOTP ratbar, Kopplung vor Zustimmung gespeichert, Klartext-SDP/TURN im WLAN, 4-GiB-Frames.
- Umgesetzt: `SecureConnection`/`LANHandshake` (verschlüsselt, gegenseitig authentifiziert), Identität nur per Schlüssel, „Immer erlauben“ entfernt, Code-Pflicht für WLAN und iCloud, Koppeln = Code + Zahlenvergleich (WLAN: auf beiden Geräten), wachsende Sperre mit getrennten Zählern, Relay speichert erst nach Zustimmung und schützt bestehende IDs, Limits für offene WLAN-Verbindungen, Authenticator-Reset entkoppelt alles.
- Re-Review fand eine Lücke im Zahlenvergleich (Zahl nur aus Schlüsseln → offline suchbar): jetzt Commit-dann-Aufdecken im WLAN, Mac-Zufallswert über iCloud. Außerdem: Schlüsselprüfung beim Reconnect nach Kopplung, Ablehnungsgründe gehen vor dem Schließen raus. Zweites Re-Review: kein Zugriffsweg mehr.
- 46 Tests grün (neu: Handshake, Manipulation/Replay, Loopback über echtes TCP inkl. falschem Mac, Riesen-Frame und Senden-vor-Schließen, Commitment, Sperre), beide Builds ok.
- Offen: Ende-zu-Ende auf Mac + iPad (Koppeln im WLAN, Verbinden mit Code, Reconnect mit Token, Koppeln über iCloud). Bestehende Kopplungen bleiben gültig, „Immer erlauben“-Einträge sind weg. Follow-ups aus dem Review (#12–#23) stehen noch aus, dazu: Limit offener WLAN-Verbindungen pro Absender (nur Verfügbarkeit), mehrere Bonjour-Einträge mit gleicher ID.

## 2026-10-30 – Sperren/Entsperren am echten iPad getestet
- 15:51:58 Mac per ⌃⌘Q gesperrt → Host meldet „Screen locked: true“ (Hinweis aufs iPad).
- 15:52:33 **vom iPad aus entsperrt**: Passwort über die iPad-Tastatur getippt, Return – kommt durch (Nutzer bestätigt, Log „Screen locked: false“). Entgegen der Erwartung in D19 ist Entsperren also möglich, solange der Nutzer angemeldet ist (nur Sperre, kein Abmelden/Neustart).
- Die Aufnahme lief dabei durch (kein „Capture stopped“), das iPad zeigte den Sperrbildschirm. Der Hinweis „kann den Sperrbildschirm nicht zeigen“ war daher falsch → jetzt eigene Nachricht `screenLocked`: Banner „Mac gesperrt – Passwort eingeben, dann Return“ mit Tastatur-Knopf, verschwindet beim Entsperren von selbst (der rote Hinweis blieb vorher stehen).
- Gespeichertes Bildprofil kommt beim Verbinden sofort an (15:47:07 und 15:49:51: 15 fps, 2560 px) – Zweifel vom Vormittag erledigt.

## 2026-10-30 – Mac erreichbar halten und aufwecken (D19)
- Mac: „Mac wach halten, solange am Strom“ (Einstellungen › Allgemein, Standard an), Bildschirm bei Sitzungsstart ein, Hinweis an das iPad, wenn der Mac gesperrt ist; Anzeige, ob „Bei Netzwerkzugriff aufwachen“ an ist.
- Wake-on-LAN: Mac sendet Netzwerkdaten pro Sitzung, iPad zeigt schlafende Macs mit „antippen zum Aufwecken“ und sucht danach mehrmals neu. 36 Tests grün, beide Builds ok, installiert.
- Am Test-Mac: läuft gerade auf Akku (wach halten greift nur am Netzteil), `womp` = 0 → Wake-on-LAN muss der Nutzer in den Systemeinstellungen einschalten.
- Offen: Test Sperren/Entsperren (Bild-Neustart, Sperr-Hinweis, ob Passwort-Tippen vom iPad durchkommt), Test Aufwecken im WLAN.

## 2026-10-30 – Energiesparen am iPad bestätigt, Aufnahme startet nach Abbruch neu
- 15:40:17 Umschaltung auf Energiesparen kam an, Mac nahm sofort 2560×1662 bei 15 fps auf (`updateConfiguration`, kein Neustart).
- Ungeklärt: davor zeigte das Menü „Energiesparen“, gesendet wurde aber „Voll“ – beim nächsten Verbinden prüfen, ob die gespeicherte Wahl sofort mit 15 fps ankommt.
- Fehler gefunden: Stoppt ScreenCaptureKit selbst (Mac gesperrt, Display aus – 15:28:01 „Keine Displays …“), blieb das Bild stehen. Jetzt neuer Versuch nach 2 s, dann alle 5 s, bis es klappt oder die Sitzung endet. Gebaut, Host neu gestartet; Test mit Sperren des Macs steht aus.

## 2026-10-30 – Energiesparen (D18), Tastatur erst nach 2 s Halten, GitHub
- Bildprofil „Automatisch / Beste Qualität / Energiesparen“ (Blatt-Symbol oben): `VideoLimits` + `videoLimits`-Nachricht, `EnergyPolicy` (Tabellentests), `PeerSession.setVideoLimits` (Test gegen echte Encoder-Parameter), Mac setzt Größe/fps per `updateConfiguration` (seriell), iPad beobachtet Stromsparmodus/Wärme/Akku/Netz, Video pausiert im Hintergrund. 32 Tests grün, beide Builds ok, aufs iPad installiert.
- Tastatur: kommt nicht mehr bei jedem Textfeld-Fokus am Mac (öffnete sich auch beim Tippen am Mac selbst), sondern nur nach 2 s stillem Halten im Feld auf dem iPad (Vibration).
- Repo auf GitHub angelegt: `tfb74/MacRemote` (privat), `master` und `m2-cloudkit` gepusht (HTTPS über `gh`, SSH-Schlüssel fehlt).
- Offen: Akku-Messung (T8) mit dem Nutzer; Profilwechsel am iPad im Mac-Log prüfen.

## 2026-10-30 – Echtes iPad über iCloud verbunden
- 15:12:00 `hello` über das Relay (`remote: true`, mit Code), 15:12:05 verbunden – Aufbau ca. 5 s, Bild 3024×1964.
- Automatische Tastatur auf echter Hardware belegt: 15:12:20 „Text focus: true“.
- Offen: Weg laut Verbindungsanzeige (Internet P2P?) und ob dabei WLAN am iPad aus war.

## 2026-10-30 – Feedback vom echten iPad: Direkt-Modus, Pencil, Auto-Tastatur, Vollbild (D17)
- Direkt-Modus (Finger = Zeiger) ist jetzt Standard, die Wahl wird gemerkt. Zoom folgt bei absoluten Bewegungen nur am Rand, bei Trackpad dem Zeiger.
- Apple Pencil: immer absolut – Hover bewegt den Zeiger, Tippen klickt, Strich = Ziehen mit gedrückter Taste, Doppeltippen/Drücken = Rechtsklick. Handballen: Finger-Touches werden 0,8 s nach jedem Pencil-Ereignis ignoriert, danach große Kontakte (> 30 pt); mit „Nur Pencil“ in den iPad-Einstellungen zeigen einzelne Finger gar nicht mehr. iOS-Ziel dafür auf 17.5.
- Tastatur automatisch: Host prüft alle 0,25 s per Bedienungshilfen, ob das fokussierte Element Text annimmt (`ControlMessage.textFocus`); iPad blendet die Tastatur ein und nur dann wieder aus, wenn sie dafür eingeblendet wurde. Chrome/Electron per `AXManualAccessibility`.
- Vollbild: Navigationsleiste und Statusleiste weg, Bild über den ganzen Bildschirm. Fingerbreite Griffe oben/unten in der Mitte holen die Leiste bzw. die Sondertasten halbtransparent übers Bild (Tippen oder Ziehen).
- Gebaut (Host + iPad), 19 Tests grün, aufs iPad installiert. Mobilfunk-Beobachtung um 14:57 endete ohne Sitzung über iCloud – Test steht noch aus.
- Offen: alles auf dem iPad ausprobieren (Pencil-Hover, Handballen, Textfelder in Safari/Chrome/Mail).

## 2026-10-30 – Erster Lauf auf echtem iPad
- Host lief nach Pause nicht mehr → neu gebaut und gestartet, Relay sofort `ready`.
- iPad Pro 11" (M4) angeschlossen: Entwicklermodus war an, per `-allowProvisioningDeviceRegistration` registriert, mit `devicectl` installiert und gestartet.
- Kopplung im WLAN per Zahlenvergleich auf echter Hardware: ok, Sitzung verbunden, natives Bild 3024×1964.
- Offen: Bedienung auf echter Hardware, Verbindung über Mobilfunk.

## 2026-10-26 – TURN-Relay vorbereitet (D16), Querformat
- Cloudflare-Doku geprüft (Endpunkt, Antwortformat, Ports, Kosten).
- Kit: `CloudflareTurn.fetch`, `IceServerConfig`, `SignalMessage.iceConfig`, `PeerSession.applyIceConfig` (inkl. Relay-Pflicht). Tests 17 → 19 (Antwort-Parsing inkl. Port-53-Filter, Nachricht).
- Host: Einstellungen › Verbindung (Key-ID, Token im Schlüsselbund, „Speichern & testen“, „Nur über Relay verbinden“); Zugangsdaten pro Sitzung vor dem Offer.
- Verifiziert: WLAN-Sitzung ohne TURN-Konfiguration unverändert. TURN selbst ungetestet – braucht Cloudflare-Key des Nutzers.
- Simulator auf Wunsch ins Querformat gedreht. Hinweis: Screenshots kommen dann hochkant; Tipp-Koordinaten in Landscape umrechnen (Screenshot (sx, sy) → Tipp (sy, 1032 − sx)).

## 2026-10-26 – Einstellungsfenster, Aufräumen, Tests
- Mac: Einstellungen (⌘, / „Einstellungen …“ im Menü) mit Allgemein (Autostart, Download-Ordner, Rechte, Einführung), Sicherheit (MacRemote-ID kopieren, Authenticator-QR, Code-Pflicht), Geräte (gekoppelte Geräte entkoppeln, WLAN-Vertrauen zurücksetzen). Menü zeigt nur noch Status, ID, fehlende Rechte, Dateien, Trennen. Öffnen des Fensters nicht selbst geklickt (Menüleiste am Mac des Nutzers).
- Aufräumen: einzige zwei Warnungen behoben (fehlender `Combine`-Import), ungenutzter Code entfernt (`RelayMailbox.requiresCode`, `MacKeyCode.modifierKeys`, `ConnectionRoute.title`). Projekt baut warnungsfrei.
- Doku: `ARCHITECTURE.md` neu (Ist-Stand statt ursprünglichem Plan), Meilensteine in `GOALS.md` aktualisiert.
- Tests 11 → 17: alle Nachrichtentypen, `FileNames.moveUnique`, Datei-Angebot ohne `purpose`, Host-Record-Abbildung inkl. Offline.

## 2026-10-26 – Zoom-Folgen verifiziert, Gesten-Hilfe, Bilder in der Zwischenablage
- Direkt-Modus + Zoom: Finger an den rechten Rand → Ansicht läuft mit (Screenshot). Native Auflösung sichtbar schärfer.
- iPad: Gesten-Hilfe beim ersten verbundenen Mal und über „?“ (verifiziert).
- Zwischenablage-Bilder über den Dateikanal (`purpose: clipboard`, eigener Callback statt Speichern; Kit-Test erweitert). Einfügen-Knopf nimmt Text oder Bild.
- **Wichtig für Tests:** Der Simulator gleicht seine Zwischenablage selbst mit der des Macs ab. Clipboard-Tests sind nur über die neuen Logzeilen („Clipboard: … to/from …“) beweiskräftig. Mit Logs belegt: Text und Bild in beide Richtungen.
- Nutzer-Zwischenablage gesichert und wiederhergestellt.

## 2026-10-26 – Zoom-Folgen, native Auflösung, Mac-Onboarding
- Direkt-Modus beim Zoomen: Ansicht folgt, wenn der Finger in die äußeren 15 % des sichtbaren Bereichs kommt (keine Drei-Finger-Geste – iPadOS nutzt die für Rückgängig). Nicht im Simulator geprüft (Simulator war mit Apple-Account-Anmeldung des Nutzers belegt).
- Stream-Grenze 2560 → 3840 px, Bitrate max. 12 → 20 Mbit/s. Retina-MacBooks und der Ultrawide (3440×1440) laufen jetzt nativ – verifiziert im Log: „Capturing display 2 at 3440x1440“. `sourceRect`-Zuschnitt bringt erst bei 5K/6K etwas, zurückgestellt.
- Mac: Willkommensfenster beim ersten Start oder bei fehlenden Rechten (Rechte mit Live-Status, Verbindungswege, MacRemote-ID, Authenticator, Autostart); wieder aufrufbar über „Einführung …“. Autostart per `SMAppService.mainApp` (nicht selbst umgeschaltet). Verifiziert: Fenster „Willkommen bei MacRemote“ erscheint.
- `HostController.shared` für MenuBar-Szene und AppKit-Fenster.

## 2026-10-25 – Dateiübertragung (D15)
- Kit: `FileTransferManager` auf eigenem Kanal „files“, 64-KB-Stücke, Gegendruck, SHA-256-Prüfung.
- Integrationstest mit zwei echten WebRTC-Sitzungen im Testprozess: 3 MB Mac→iPad + 300 KB iPad→Mac, Bytes identisch; Verbindung 0,57 s, Übertragung 1,1 s. (Löst am Mac einen Firewall-Dialog für „xctest“ aus – „Nicht erlauben“ reicht.)
- Host: Empfang nach `~/Downloads/MacRemote`, Menüpunkt „Datei an iPad senden …“ (NSOpenPanel), Status im Menü.
- Client: Dateiauswahl in der Leiste, Fortschrittsanzeige, Empfang nach Dokumente/„Vom Mac“ (Dateien-App), neutrale Info- statt roter Fehlermeldung.
- Im Simulator verifiziert: iPad→Mac 1,5 MB, SHA-256 identisch, Info-Hinweis. Mac→iPad in der App nicht geklickt (öffnet Dateiauswahl am Mac des Nutzers) – über den Integrationstest abgedeckt.

## 2026-10-25 – Sitzungs-Token
- Nach einer Sitzung mit gültigem Authenticator-Code gibt der Mac ein Token aus (12 h, nur für dieses Gerät, nur als SHA256 gespeichert, beim Entkoppeln widerrufen). Client schickt es als `t:<token>` im hello → Reconnect und neue iCloud-Sitzungen ohne Code-Abfrage. Abgelehnt → Client verwirft es und fragt wieder nach dem Code.
- Tests: Token gerätegebunden, Ablauf, Widerruf (12/12 grün). Laufzeittest offen (braucht echten Code).

## 2026-10-25 – Autonome Runde: Liste, Offline, Aufnahmefehler, Zwischenablage
- Liste zeigt pro Mac, was ein Tipp tut („Verbindet lokal im WLAN · lange drücken für iCloud“, „Verbindet über iCloud“, „Offline“, „zum Koppeln antippen“).
- Aufnahmefehler werden als Hinweis (`ControlMessage.notice`) aufs iPad geschickt statt nur schwarzem Bild – nicht live getestet (Fehler lässt sich nicht gefahrlos auslösen).
- Offline beim Beenden: `applicationShouldTerminate` wird bei SwiftUI-MenuBar-Apps nicht aufgerufen → `applicationWillTerminate` + Runloop max. 3 s. Verifiziert: Mac erscheint auf dem iPad als „Offline“. Test-Hinweis: Host per `osascript -e 'tell application id "com.felixbaumann.macremote.host" to quit'` beenden, `pkill` umgeht das.
- Bonjour-TXT `id` = Geräte-ID; Liste führt WLAN- und iCloud-Eintrag per ID zusammen (verifiziert: eine Zeile).
- Zwischenablage Text beidseitig verifiziert (inkl. Umlaute/€/–): Mac→iPad automatisch (changeCount-Polling 0,5 s), iPad→Mac per `PasteButton`. Im Simulator fragt iOS trotz PasteButton nach (simulierter Tipp zählt nicht als echte Geste). Nutzer-Zwischenablage vorher gesichert und wiederhergestellt.

## 2026-10-25 – Ende-zu-Ende über iCloud mit TOTP verifiziert
- Kopplung per Zahlenvergleich im WLAN bestätigt (beide 647 418).
- Über iCloud: falscher Code → Mac lehnt nach ~3 s ab, Antwort kommt an; echter Code → verbunden nach ~5 s, Live-Bild.
- Erster Nutzerversuch scheiterte nicht technisch: es wurde nichts über iCloud gesendet, stattdessen eine WLAN-Sitzung gestartet (Antippen bevorzugt WLAN). Relay-Logging (gesendet/empfangen) ergänzt.

## 2026-10-25 – Kopplung per Zahlenvergleich (D14), TOTP-Fix
- Fehler: Kopplung mit korrektem Authenticator-Code meldete „Mac nicht bereit.“ – `?? "Mac nicht bereit."` ersetzte das Erfolgs-`nil`. Behoben (`d4ffdcb`).
- Neu: Zahlenvergleich im WLAN (Liste antippen) und über das Relay („Mac hinzufügen“ ohne Code). 11/11 Tests.
- Test WLAN: iPad zeigt „647 418“ und wartet auf Bestätigung am Mac (Nutzer).

## 2026-10-25 – D13: MacRemote-ID + Authenticator (TOTP)
- Nutzerwunsch: Anmeldung per TOTP/Authenticator. Umgesetzt als ID + Code (TeamViewer-Prinzip), Signaling in der Public DB nur per Record-ID (keine Index-Einrichtung), Ende-zu-Ende verschlüsselt.
- Private-DB-Mailbox entfernt. 10 Kit-Tests grün (u. a. RFC-6238-Vektoren, Schlüsselableitung beidseitig gleich, AAD verhindert Umbenennen).
- Test: Kopplung mit falschem Code → „Falscher Code.“ auf dem iPad, Ablehnung im Host-Log. Erfolgsfall braucht echten Code des Nutzers.

## 2026-10-25 – M2: erste Verbindung über iCloud
- Ursachen der Verzögerung: (1) Client-App-ID war nie mit dem Container verknüpft (Simulator-Builds legen kein Profil an) → Geräte-Build nachgeholt, danach ~5 min Verteilung bei Apple; (2) Simulator und Mac hatten verschiedene Apple-IDs (CloudKit-User `_12ca…` vs `_34a2…`).
- Nach Umstellung des Simulators auf die Mac-ID: Mac in der Liste mit iCloud-Symbol, „Über iCloud verbinden“ → hello nach ~2 s, Bild nach ~7 s.
- Erkenntnis: „gleiche Apple-ID auf beiden Geräten“ ist für Betrieb ungeeignet (Firmen-Mac + privates iPad, Fremdhilfe) → Umbau auf Kopplung per Code (D13).

## 2026-10-25 – M2: signierter Build, Host in iCloud online
- Nach PLA-Zustimmung: Mac musste als Entwicklungsgerät registriert werden (`-allowProvisioningDeviceRegistration`), dann Build mit iCloud-/Push-Entitlements ok (Host und Client).
- Host: „Couldn't get container configuration“ direkt nach Container-Erstellung → automatische Wiederholung eingebaut, nach ~1 min `ready`.
- Bildschirmaufnahme-Recht hat den Wechsel auf automatische Signierung überstanden; LAN-Reconnect des alten Clients klappte sofort.
- Client: Simulator hat keinen iCloud-Account (Status 3) → `CKAccountChanged`-Beobachtung + Wiederholung eingebaut. Cloud-Verbindungstest wartet auf Anmeldung im Simulator.

## 2026-10-25 – M2: CloudKit-Signaling gebaut (ungetestet, PLA-Blocker)
- M1 committet (`273110e` auf `master`), Branch `m2-cloudkit` angelegt.
- Signierter Build scheitert: Apple verlangt Zustimmung zur aktuellen Program License Agreement → kein Profil mit iCloud/Push.
- Trotzdem gebaut: `CloudKitMailbox`/`CloudKitSignalingChannel` (D10), Kandidaten-Bündelung (D11), Absender-Prüfung (D12), Host-Präsenz + Push, Client-Liste aus Bonjour + iCloud mit Weg-Auswahl.
- Tests 7/7 grün, beide Apps kompilieren ohne Signierung.

## 2026-10-25 – Reconnect, Zoom-Fix und Cursor-Sync verifiziert, Logging
- Reconnect: Host mitten in der Sitzung beendet und neu gestartet → Client verbindet sich selbst (zweimal geprüft, laut Log nach ~2 s).
- Zoom-Rand-Fix: vergrößertes Bild füllt den Bildschirm, kein schwarzer Rand mehr.
- Cursor-Sync bei lokaler Bewegung: Mac-Cursor per Skript auf (300,300), Client-Wischen → (458,300) = exakt +158 px.
- Neu: `os.Logger` im Kit (peer/signaling/session/capture) und im Host.
- Die zwischenzeitlich leere Liste vertrauter Geräte ist ungeklärt (vermutlich Menüpunkt geklickt); Zurücksetzen wird jetzt geloggt.

## 2026-10-25 – Tests der M1-Abrundung, Reconnect
- Schwarzes Bild nach Neusignierung: Host wurde von macOS nach Rechtevergabe neu gestartet (PID 47112 → 47191), kein Absturz. Neu verbinden → Bild da.
- Verifiziert: verbinden ohne Rückfrage (vertrautes Gerät), Cursor-Sync beim Verbinden, Overlay (RTT 0–10 ms, 28–29 FPS, LAN direkt), Pinch-Zoom, Titel.
- Fehler: Zoom zeigte im Hochformat den schwarzen Rand → Begrenzung auf den Bildbereich umgestellt.
- Neu: Cursor-Meldung bei lokaler Mausbewegung, Auto-Reconnect (3 Versuche), Host übernimmt neue Verbindung desselben Geräts, Neuverbinden beim Zurückkehren in die App.
- Blockiert: Liste vertrauter Geräte am Mac ist leer, Freigabe-Dialog unbeantwortet → Reconnect-Test steht aus.

## 2026-10-25 – Erster Ende-zu-Ende-Erfolg, M1-Abrundung
- Nach Freigabe: Mac-Bildschirm live im iPad-Simulator. Erster Versuch scheiterte, weil der Host beim Erteilen der Bildschirmaufnahme neu startete (neue PID) – kein Code-Fehler.
- Eingabe verifiziert: Wischen im Simulator bewegte den Mac-Cursor (1304,375) → (1512,808).
- Fehler gefunden: Client startete mit Cursor in der Mitte → Sprung. Fix: `ControlMessage.cursorPosition` vom Host.
- Neu: Pinch-Zoom, Statistik-Overlay (`PeerSession.fetchStats`), Titel-Fix, „Immer erlauben“ (D8), feste Signierung (D9).
- Beide Apps bauen, 4/4 Tests grün. Neuer Host + Client gestartet, wartet auf Freigabe.

## 2026-10-25 – Erster Build und Laufzeittest
- Arbeitsstruktur angelegt: `CLAUDE.md`, `docs/GOALS|CURRENT_TASK|NEXT_STEPS|WORKLOG|DECISIONS|ARCHITECTURE.md`.
- `xcodegen generate`; MacHost und RemoteClient bauen ohne Fehler (ein `let`-Fehler in `HostController.endSession` behoben).
- Host gestartet: Bonjour-Dienst „MacBook Pro von Felix“ sichtbar.
- iPad-Simulator: Mac in der Liste, Antippen → TCP-Signaling, `hello` kommt an, Client zeigt „Bitte am Mac bestätigen“.
- Offen: Freigabe + Rechte am Mac durch Nutzer, danach Video-/Input-Test.

## 2026-10-25 – Projektstart, M1-Code
- Architektur geplant (`docs/ARCHITECTURE.md`), Entscheidungen D1–D7 festgehalten.
- MacRemoteKit: Protokoll, Bonjour-Signaling, WebRTC-`PeerSession`. `swift test`: 4/4 grün.
- MacHost: ScreenCaptureKit → WebRTC (H.264, max. 2560 px, 30 fps, Wiederholung des letzten Frames bei Standbild), CGEvent-Input, NSAlert-Freigabe, Menüleiste mit Rechte-Status, Display-Wechsel.
- RemoteClient: Bonjour-Hostliste, Video, Gesten, Soft-/Hardware-Tastatur, Sondertasten-Leiste, Display-Menü.
- Offen: Xcode-Build beider Apps, Laufzeittest.
