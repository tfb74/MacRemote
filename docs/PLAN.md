# Gesamtplan (Stand 2026-12-08)

Alle offenen und fehlenden Aufgaben in einer Liste. **A** = macht der Agent ohne Rückfrage, **N** = braucht den Nutzer (Gerät, Account, Entscheidung). Erledigtes wird hier abgehakt und im WORKLOG beschrieben. Entscheidungen: D32 (alle Richtungen).

## Phase 0 – Aufräumen
- [x] A: Co-Modus (D31) bauen, prüfen, committen.

## Phase 1 – Protokoll für alle Richtungen (D32)
- [x] A: Host meldet Plattform (`mac` / `windows`) im Handshake (`accepted`), optional, alte Clients ignorieren es. Swift, Rust, JS, Testvektoren, `PROTOCOL.md`.
- [x] A: Tastenregel festlegen: Der Host setzt Modifier 1:1 um (Mac: ⌘ ⌥ ⌃; Windows: command = Win, option = Alt, control = Strg). Der **Client** passt an: Ist der Host Windows, sendet iPad/Mac-Client ⌘ als Strg (Einstellung), der Windows-Client sendet Strg als Strg und Win als Win.
- [x] A: iPad-Client: Host-Plattform merken, Kürzel und Sondertastenleiste danach (Strg statt ⌘, „Win“ statt ⌘-Symbol).
- [x] A: Windows-Client: bei Windows-Host keine Strg/Win↔⌘-Vertauschung.

## Phase 2 – Mac-Client (M7)
- [x] A: Ziel `MacClient` in `project.yml` (macOS 14), teilt `SessionController` und Startseite mit `RemoteClient` (`#if os(iOS)` an den wenigen UIKit-Stellen).
- [x] A: Mac-Sitzungsfenster: Video (`RTCMTLNSVideoView`), Maus absolut, Rad/Trackpad, Rechtsklick, Tastatur (Keycodes 1:1 vom Mac), Monitorwahl, Vollbild.
- [x] A: Zwischenablage (NSPasteboard), Dateien per Drag & Drop.
- [x] A: ⌘-Kürzel gehen an den Host (performKeyEquivalent, auch ⌘Q/⌘W); ⌘-Tab/⌘-Leertaste über das Menü „Tasten“ (Abfangen per Event-Tap geht in der Sandbox nicht).
- [x] A: Übersetzungen de/es, Build grün, Start: findet Dev-Host im WLAN, iCloud bereit, Code-Abfrage erscheint.
- [x] N: Mac-Client mit dem Dev-Host koppeln (Authenticator-Code + Bestätigung am Mac), Sitzung bedienen. Belegt 2026-12-08 13:49 (Log: Authenticator-Code, Sitzung verbunden, 30 fps / 3840 px, Textfokus wechselt).
- [ ] N: Mac → Mac mit zweitem Mac testen.

## Phase 3 – Windows-Host (M8)
- [x] A: Machbarkeit: WebRTC-Senden. Nativ in Rust mit webrtc-rs + H.264 (D34); Loopback-Test mit echtem webrtc-rs-Client grün.
- [x] A: Tastenumsetzung `MacKeyCode` → Windows-Scancode (mit Tests, läuft auch auf dem Mac).
- [x] A: Eingabe per `SendInput` (Maus absolut, Rad, Tasten, Text als Unicode; Stufe 1 nur Hauptmonitor, eigene Fenster gesperrt).
- [x] A: Host-Rolle im Handshake/Kopplung (Gegenstück zum Client-Code in Rust), Sitzungs-Token, Authenticator.
- [x] ~~A: Stufe 1: Bild über WebView2 `getDisplayMedia`~~ – entfällt, Stufe 2 direkt gebaut (D34).
- [x] A: Stufe 2 (unbeaufsichtigt, D34, Commit 595f267): DXGI Desktop Duplication + Mauszeiger, BGRA→NV12, H.264 über Media Foundation, webrtc-rs (Video + `control`/`files`), Keyframe auf PLI, Monitorliste, eigene Fenster ausschließen.
- [x] A: Bonjour-Anmeldung `_macremote._tcp` und Host-Befehle als Tauri-Plugin `host` (Commit efc7e89).
- [x] A: Freigabe-Dialog und Host-Ansicht „Dieser PC“ in der Windows-App (Commit c6fde1d).
- [ ] A: Zwischenablage, Dateien, Relay-Record schreiben (Internet).
- [x] A: `cargo check` für Windows grün, `cargo test` grün (68). Offen: Debug-Linken mit mingw scheitert („export ordinal too large“); Release-Build prüfen.
- [ ] A: Probelauf auf dem Mac: Mac-Client koppelt mit der Windows-App als Host (ohne Bild). Authenticator einrichten und Host einschalten geht; die Verbindung blockiert die verwaltete (MDM-)Firewall dieses Macs mit einer alten Regel, die sich nicht löschen lässt. Weiter auf dem Windows-PC (N-Punkt unten).
- [ ] A: Monitorliste, `maxPixelDimension`, Hardware-Encoder.
- [ ] A: Text „Bitte die Verbindung am Mac bestätigen“ im Client passt nicht, wenn der Host ein PC ist (Plattform ist vor `accepted` unbekannt).
- [ ] N: Tests auf Windows 11: iPad → Windows, Mac → Windows, Windows → Windows.

## Phase 4 – Bestehende offene Punkte
- [ ] A: Sitzungs-Token auf dem iPad im Schlüsselbund (NEXT_STEPS 7).
- [ ] A: Dateiübertragung: Abbrechen-Knopf (NEXT_STEPS 12).
- [ ] N: iPad-Tests (Bedienung, Zoom, Mobilfunk, Akku-Messung T8).
- [ ] N: Windows-Client-Tests auf Windows 10/11 (24), Sitzung übers Internet belegen.
- [ ] N: SignPath-Antrag, Developer-ID-Zertifikat, Notarisierung, App Store Connect, CloudKit-Schema Production (erledigt 2026-12-08) + Production-Token.
- [x] N: Mac-Name im öffentlichen `host-`-Record: Platzhalter, echter Name versiegelt nach der Kopplung (D33).
- [ ] N: Cloudflare/TURN (zurückgestellt), Spanisch durch Muttersprachler.
- [ ] N: Neuer Produktname (beschlossen, Auswahl später).

## Fragen an den Nutzer
Werden während der Arbeit hier gesammelt und am Ende gestellt.
1. Mac-Client mit dem Dev-Host koppeln – **erledigt** (2026-12-08).
2. Windows-11-Gerät für Host- und Client-Tests verfügbar? → **Ja** (Nutzer, 2026-12-08).
3. Bildaufnahme Windows-Host → **Ziel unbeaufsichtigt** (Nutzer, 2026-12-08: „hauptsache am ende kommt unbeaufsichtigt raus“, Weg frei). Umgesetzt direkt nativ (D34): DXGI Desktop Duplication → H.264 über Media Foundation → webrtc-rs; Stufe 1 entfällt.
4. Zweig `all-directions` nach den Tests in `m2-cloudkit` zusammenführen? → **Ja, nach den Tests** (Nutzer, 2026-12-08).
5. Neuer Produktname (später).
