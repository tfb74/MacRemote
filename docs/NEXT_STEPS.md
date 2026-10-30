# Nächste Schritte

Reihenfolge = Priorität. Oberster Punkt wird nach Abschluss von CURRENT_TASK dorthin verschoben.

## Als Nächstes
1. **Test mit echtem iPad** (Nutzer): App per Xcode aufs Gerät, Kopplung im WLAN, dann WLAN aus → über iCloud/Mobilfunk verbinden, Verbindungsanzeige prüfen.

## M1 – Abrundung
3a. Schärfe bei 5K/6K-Displays: bei Zoom nur den sichtbaren Ausschnitt streamen (`sourceRect`) – erst sinnvoll, wenn der Stream unter der nativen Auflösung liegt.
3c. Kontrollierter Test von Tastatur/Rechtsklick/Drag/Scrollen, z. B. gegen ein eigenes Test-Fenster auf dem Mac.


## M2 – Internet ohne eigenen Server
5. (M2-Code steht, siehe CURRENT_TASK – Tests nach PLA-Zustimmung.)
6. CloudKit-Schema für Production deployen (CloudKit Console), bevor TestFlight/App Store.
7. Sitzungs-Token im Schlüsselbund statt nur im Speicher? (heute: Neustart der iPad-App → Code erneut)

## M3 – Barrieren
9. (TURN gebaut, D16) – **zurückgestellt**: Nutzer möchte vorerst keinen Cloudflare-Account. Ohne Key läuft alles ohne Relay.
10. Tests: Mobilfunk, Hotspot, Mac im Full-Tunnel-VPN.
10a. Für App-Store-Kunden: Cloudflare Worker gibt TURN-Zugangsdaten aus (Token nicht beim Kunden).

## M4 – Features
12. Dateiübertragung: Abbrechen-Knopf, mehrere parallele Anzeigen, Ordner (heute nur einzelne Dateien nacheinander).

## M5 – Produktreife
13. **Sprachen de/en/es** (D23) – fertig, vom Nutzer am Gerät geprüft und freigegeben (2026-10-30). Vor dem App Store: Spanisch durch Muttersprachler (13a).
13a. App-Store-Metadaten (Beschreibung, Keywords, Screenshots) auf de/en/es. Bedingung für den App Store: Spanisch von einem Muttersprachler geprüft, keine `needs_review` mehr im Katalog.
14. Developer-ID-Signatur + Notarisierung (Mac), TestFlight (iOS): Skripte und Konfiguration fertig (D21, `docs/RELEASE.md`). Offen (Nutzer): Developer-ID-Zertifikat, Notarisierungs-Zugang, App-Eintrag in App Store Connect; danach erster Lauf beider Skripte.
15. Pairing fremder Macs (Public DB + Einmal-PIN), Monetarisierung.
16. **Energiesparen auf dem iPad** – umgesetzt (T0–T7, D18), offen nur die Akku-Messung (T8, Blocker in CURRENT_TASK). (Spec: `~/.claude/own-specs/MacRemote/ipad-energy-saving.md`, freigegeben). Bildprofil „Automatisch / Beste Qualität / Energiesparen“ in der Sitzungsleiste; Hintergrund = Video pausieren. Erst nach Abschluss von „Test mit echtem iPad“ nach `CURRENT_TASK.md` ziehen, mit T1–T8 als Checkliste:
    - T1 `VideoLimits` + Nachricht `videoLimits` (Kit, Host-Switch)
    - T2 `EnergyPolicy` (reine Funktion, Tests)
    - T3 `PeerSession.setVideoLimits` (Encoder: Bitrate/fps/Pause)
    - T4 Host übernimmt Limits (`ScreenCapturer.updateConfiguration`, serialisiert)
    - T5 Client: Profilwahl im Menü, Limits senden, Stats-Overlay
    - T6 Client: Gerätezustand (Stromsparmodus, Wärme, Akku, Mobilfunk/Hotspot)
    - T7 Client: Video im Hintergrund pausieren
    - T8 Messung am echten iPad, D18, ARCHITECTURE.md
    - Entscheidung (Nutzer, 2026-10-30): „Automatisch“ darf auf 15 fps fallen bei Mobilfunk/Hotspot, Datensparmodus, Stromsparmodus, Wärme, Akku ≤ 20 % ohne Ladekabel; „Beste Qualität“ bleibt wählbar. Ausnahme zu „≥ 30 fps“ steht in `GOALS.md`, später auch in D18.
    - Folgeideen: Zoom-Ausschnitt streamen (3a) mit Energiesparprofil koppeln, HEVC prüfen, Relay-Polling auf Mobilfunk verlangsamen, Hinweis „Mac-Dunkelmodus spart iPad-Akku“.
