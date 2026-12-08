# Entscheidungen

Format: Entscheidung – Grund – verworfene Alternativen.

### D1 – WebRTC als Transport (2026-10-25)
`stasel/WebRTC` (vorkompiliertes libwebrtc, M155). Liefert ICE/NAT-Traversal, DTLS-Verschlüsselung, Congestion Control, Hardware-H.264 und DataChannels in einem.
*Verworfen*: eigenes TCP/QUIC + VideoToolbox (NAT-Traversal selbst bauen), Tailscale (muss überall installiert sein).

### D2 – Kein eigener Server (2026-10-25)
Signaling über CloudKit (M2), STUN öffentlich (Google/Cloudflare), TURN gemietet (Cloudflare Realtime TURN) für Full-Tunnel-VPN/symmetrisches NAT. Bis M2: Bonjour im LAN.
*Verworfen*: eigener Signaling-/TURN-Server auf VPS (Betriebsaufwand, Wunsch des Nutzers).

### D3 – Mac-Host außerhalb des Mac App Store (2026-10-25)
CGEvent-Posting braucht Bedienungshilfen-Rechte, das verbietet die App-Sandbox. Vertrieb per Developer ID + Notarisierung wie TeamViewer/AnyDesk. iOS-App geht normal in den App Store.

### D4 – Host bietet an (2026-10-25)
Client verbindet sich, sendet `hello`, Mac zeigt Freigabe-Dialog, Host erstellt Offer mit Video-Track + DataChannel „control“. Grund: Host besitzt die Medien; Freigabe passiert vor jedem Medienfluss.

### D5 – Protokoll JSON über DataChannel (2026-10-25)
`ControlMessage` als Codable-JSON, Koordinaten normalisiert (0…1) aufs aktive Display, Tasten als macOS-Keycodes (positional, Layout wendet der Mac an). Einfach debugbar; binäres Format erst bei Bedarf.

### D6 – Projekt via XcodeGen (2026-10-25)
`project.yml` ist die Quelle, `.xcodeproj` wird nicht eingecheckt. Reproduzierbar und diff-freundlich.

### D8 – „Immer erlauben“ per Geräte-ID (2026-10-25) – *ersetzt durch D20*
Client sendet im `hello` eine pro Installation zufällige UUID; der Host merkt sich vertraute IDs in UserDefaults und fragt dann nicht mehr. Bewusst schwach: im LAN-Signaling unverschlüsselt und damit kopierbar. Ab M2 ersetzt durch CloudKit Private DB (nur eigene Apple-ID) bzw. kryptografisches Pairing.
*Verworfen*: jede Verbindung bestätigen (macht autonomes Testen unmöglich), Gerätename als Kennung (trivial fälschbar).

### D9 – Signierung mit privatem Team (2026-10-25)
Team `87G432SJNY` (felix@baumannheim.de), Host manuell mit „Apple Development“ signiert. Grund: Ad-hoc-Signatur ändert sich bei jedem Build, macOS vergisst dann Bildschirmaufnahme/Bedienungshilfen.

### D10 – CloudKit-Signaling: Postfach in eigener Zone (2026-10-25)
Private DB, Zone „MacRemote“, Datensätze `Device` (Präsenz, Heartbeat 60 s, „online“ < 150 s) und `Signal` (to/from/session/payload, Empfänger löscht). Benachrichtigung per `CKDatabaseSubscription` (stiller Push) plus Polling (1 s während Verbindungsaufbau, sonst 15 s). Nachrichten älter als 120 s werden verworfen. Signierung dafür auf „Automatic“ umgestellt (Profil mit iCloud + Push nötig; ersetzt die manuelle Signierung aus D9, Team bleibt).
*Verworfen*: `CKQuerySubscription` (in privaten Custom Zones nicht unterstützt), reines Polling (Akku/Latenz), Public DB (fremde Geräte – kommt erst mit Pairing).

### D11 – Gebündelte ICE-Kandidaten bei langsamem Signaling (2026-10-25)
Über CloudKit kostet jede Nachricht ~0,5–2 s. Ein Kanal mit `bundlesCandidates == true` (`SignalingChannel`, heute nur `RelaySignalingChannel`) lässt `PeerSession` sammeln alle Kandidaten (`gatherOnce`, max. 3 s) und schickt sie in Offer/Answer mit – 3 Nachrichten pro Verbindungsaufbau statt Dutzenden. LAN bleibt bei Trickle-ICE. Der Kanal entscheidet, nicht der Aufrufer: neue Signaling-Wege brauchen so keine Änderung an `PeerSession`.

### D12 – Absender-Prüfung bei Cloud-`hello` (2026-10-25)
Die Geräte-ID im `hello` muss der `from`-ID des Signal-Datensatzes entsprechen, sonst Ablehnung. Vertrauen läuft weiter über die Liste aus D8 – dieselbe ID wie im LAN, „Immer erlauben“ gilt also für beide Wege.

### D13 – MacRemote-ID + TOTP statt „gleiche Apple-ID“ (2026-10-25)
Ersetzt D10 (private DB). Die private DB setzt dieselbe Apple-ID auf Mac und iPad voraus – scheitert bei Firmen-Mac + privatem iPad und bei Fremdhilfe.
- Jeder Mac hat eine feste **MacRemote-ID** (8 Zeichen) und ein **TOTP-Geheimnis** (RFC 6238, SHA1, 6 Stellen, 30 s), eingerichtet per QR in einer beliebigen Authenticator-App.
- **Koppeln**: iPad gibt ID + aktuellen Code ein → Kopplungsanfrage (Curve25519-Schlüssel, Code darin verschlüsselt) → Mac prüft Code → gekoppelt, ohne Klick am Mac.
- **Verbinden**: standardmäßig Code bei jeder Sitzung (abschaltbar). Benutzte Codes werden nicht wieder akzeptiert; nach 5 Fehlversuchen 60 s Sperre.
- **Transport**: öffentliche CloudKit-DB, Zugriff nur per Record-ID (keine Such-Indizes → keine Schema-Einrichtung nötig). Pro Richtung ein nummerierter Kanal mit geheimer ID (HMAC aus gemeinsamem Schlüssel), Inhalt ChaChaPoly-verschlüsselt mit Record-Name als AAD. Absender löscht eigene Datensätze nach 5 min (nur der Ersteller darf löschen).
- Voraussetzung: auf beiden Geräten irgendein iCloud-Account (zum Schreiben in die Public DB) – welcher, ist egal.
*Verworfen*: reiner Kopplungscode ohne TOTP (braucht Klick am Mac), CKShare (umständliche Einladung), Public DB mit Queries (braucht Index-Einrichtung in der CloudKit Console).

### D14 – Kopplung per Zahlenvergleich (2026-10-25)
Wunsch des Nutzers: so einfach wie „Gerät zeigt Zahl, anderes bestätigt“. Umgesetzt als Numeric Comparison (wie Bluetooth): Beide Geräte tauschen öffentliche Schlüssel aus, zeigen dieselbe 6-stellige Zahl (SHA256 über beide Schlüssel), am Mac „Stimmt überein“. Ein Angreifer dazwischen müsste Schlüssel tauschen → andere Zahlen.
- **WLAN**: ungekoppelten Mac in der Liste antippen (Bonjour-Signaling, keine ID nötig).
- **Überall**: „Mac hinzufügen“ mit MacRemote-ID, Code-Feld leer → Anfrage über das Relay, Mac zeigt Zahl.
- Danach dauerhaft gekoppelt, Fernzugriff über das Relay. Authenticator-Code (D13) bleibt für Koppeln ohne Person am Mac und als zweiter Faktor pro Sitzung.
*Verworfen*: 2-stellige Zahl (100 Möglichkeiten, ratbar), Zahl abtippen statt vergleichen (mehr Aufwand, kein Sicherheitsgewinn).

### D15 – Dateiübertragung über eigenen DataChannel (2026-10-25)
Zweiter, geordneter und zuverlässiger Kanal „files“ neben „control“, damit große Dateien nie Eingaben verzögern. Steuerframes als Text (offer/complete/cancel), Daten als Binärframes (16-Byte-ID + 64 KB). Gegendruck über `bufferedAmount` (Pause ab 4 MB, weiter bei `didChangeBufferedAmount`). SHA-256 Ende-zu-Ende geprüft. Dateinamen werden auf den letzten Pfadteil reduziert (kein Pfad-Trick). Ablage: Mac `~/Downloads/MacRemote`, iPad Dokumente „Vom Mac“ (in der Dateien-App sichtbar).
*Gemessen*: 3,3 MB in 1,1 s über Loopback.

### D16 – TURN über Cloudflare, Zugangsdaten vom Mac (2026-10-26)
Für Netze ohne direkte Verbindung (Full-Tunnel-VPN, strenge Firmen-Firewalls) nutzt WebRTC Cloudflare Realtime TURN, inkl. TURNS auf TCP 443. Der langlebige API-Token liegt **nur im Schlüsselbund des Macs** (Einstellungen › Verbindung). Pro Sitzung holt der Mac kurzlebige Zugangsdaten (`POST rtc.live.cloudflare.com/v1/turn/keys/<id>/credentials/generate-ice-servers`, TTL 24 h) und schickt sie als `SignalMessage.iceConfig` vor dem Offer ans iPad (über verschlüsseltes Relay bzw. LAN). Port-53-Adressen werden verworfen. Ohne Konfiguration oder bei Fehler läuft die Sitzung wie bisher ohne TURN. Testschalter „Nur über Relay verbinden“ setzt `iceTransportPolicy = .relay` auf beiden Seiten.
Kosten laut Cloudflare: 1.000 GB/Monat frei (geteilt mit SFU), danach 0,05 $/GB Egress; STUN kostenlos.
*Später*: Für App-Store-Kunden ohne eigenen Cloudflare-Account muss ein kleiner Cloudflare Worker die Zugangsdaten ausgeben (Token dann dort statt am Mac).
*Verworfen*: Token in der iOS-App (wäre auslesbar), eigener coturn-Server (Betrieb), öffentliche Gratis-TURN-Server (unzuverlässig, Vertrauen).

### D17 – Finger ist der Zeiger, Pencil absolut, Tastatur per Fokus (2026-10-30)
Feedback vom echten iPad: Direkt-Modus als Standard (Trackpad bleibt wählbar). Der Pencil ist immer absolut (Hover = Bewegen, Strich = Ziehen). Handballen werden ignoriert, solange der Pencil aktiv ist (zeitbasiert + Kontaktgröße + Systemeinstellung „Nur Pencil“) – iPadOS liefert dafür kein fertiges Signal für eigene Views. Ob ein Textfeld den Fokus hat, ermittelt der Mac per Accessibility-API (Recht ist ohnehin da) und meldet es als `textFocus`.
Die Bedienleisten liegen eingeklappt hinter fingerbreiten Griffen, damit der Mac-Bildschirm das ganze Display nutzt.
*Verworfen*: Tastatur nach jedem Klick öffnen (nervt), Textfeld-Erkennung im Videobild (unzuverlässig), Auto-Ausblenden der Leisten per Timer (unberechenbar).

### D18 – Energiesparen: Client wünscht Grenzen, Host setzt sie um (2026-10-30)
Schätzung iPad Pro 11" (M4), WLAN, 50 % Helligkeit: ca. 7–10 %/h bei ruhigem Bild, 9–13 %/h typisch, 11–16 %/h bei viel Bewegung; das Display ist der größte Posten. Der Mac sendet bei ruhigem Bild ohnehin nur ~2 fps (Wiederhol-Timer).
- Zwei Profile: **Voll** (30 fps, bis 3840 px, 20 Mbit/s) und **Energiesparen** (15 fps, Pixelgröße des iPad-Fensters, 6 Mbit/s – bei Zoom 1 weiter scharf). „Automatisch“ (Standard) als reine Funktion im Kit, Reihenfolge siehe ARCHITECTURE.
- Nachricht mit Zahlen statt Profilnamen (Host kennt die iPad-Größe nicht), vom Host begrenzt; Auflösung an der Quelle (ScreenCaptureKit) statt `scaleResolutionDownBy` (Mac würde sonst voll aufnehmen und in Software skalieren).
- `PeerSession` bekommt dafür `setVideoLimits` – additiv, keine Signaling-Änderung (die CLAUDE.md-Regel betrifft neue Signaling-Wege).
- Ausnahme zum Produktziel „≥ 30 fps“ vom Nutzer bestätigt (GOALS.md).
- Im Hintergrund wird das Video pausiert; `.inactive` nicht (Bild kann sichtbar bleiben). Auto-Sperre bleibt aktiv.
*Verworfen*: Profil-Enum im Protokoll, drittes „Extrem“-Profil (Display dominiert), fps-Senkung bei Eingabepause (stilles Bild kostet kaum), Hysterese beim Akku (sinkt ohne Kabel nur).

### D19 – Erreichbarkeit: wach halten + Wake-on-LAN (2026-10-30)
Schläft der Mac, läuft der Host nicht und kann keine iCloud-Anfrage annehmen. Deshalb:
- **Wach halten** (Standard an, nur am Netzteil): `IOPMAssertion PreventUserIdleSystemSleep`; der Bildschirm darf ausgehen. Bei Sitzungsstart schaltet `IOPMAssertionDeclareUserActivity` ihn ein, während der Sitzung bleibt er an.
- **Wake-on-LAN im selben WLAN**: Der Mac schickt bei jeder Sitzung MAC/IPv4/Broadcast (`ControlMessage.wakeInfo`), das iPad speichert sie pro Mac-Name und sendet Magic Packets (Unicast an die letzte IP + Subnetz-Broadcast). Voraussetzung am Mac: „Bei Netzwerkzugriff aufwachen“ (`womp`). Broadcast kann iOS ohne Multicast-Entitlement verweigern – Unicast erreicht kabelgebundene Macs bzw. einen Bonjour-Sleep-Proxy (Apple TV/HomePod).
- **Gesperrter Mac**: Der Sperrbildschirm ist auf dem iPad zu sehen, und Entsperren vom iPad klappt (getestet 2026-10-30): Passwort tippen + Return. Der Host blendet dazu einen Hinweis ein. Nach Abmelden oder Neustart (Anmeldefenster, kein Benutzer-Kontext) läuft der Host nicht; dafür bräuchte es einen Helper im LoginWindow-Kontext (wie TeamViewer) – zurückgestellt (D3).
*Verworfen*: Wecken von unterwegs (bräuchte ein immer laufendes Gerät im Heimnetz, z. B. Router-WoL – widerspricht „ohne Server“), Power Nap (Apps laufen dort nicht).

### D20 – Sicherheitsmodell: nur gekoppelte Schlüssel, Koppeln mit Code *und* Bestätigung (2026-10-30)
Nach dem Security-Review: Niemand von außen darf herein. Einziges hingenommenes Risiko: der Nutzer bestätigt am Mac **und** gibt seinen Authenticator-Code weiter.
- **WLAN-Signaling verschlüsselt und gegenseitig authentifiziert** (`SecureConnection`, `LANHandshake`): 3 Nachrichten wie Noise (ee/es/se mit Curve25519, Transcript in HKDF), danach ChaChaPoly mit Zählernonces je Richtung; Frames max. 256 KiB, Handshake-Timeout 10 s. Das iPad verlangt den Schlüssel des gekoppelten Macs – ein Bonjour-Dienst mit gleicher TXT-`id` kommt nicht weiter. Bonjour-Zuordnung nur noch per TXT-`id`, nicht per Name.
- **Identität = bewiesener Schlüssel**, nie die behauptete Geräte-ID. „Immer erlauben“ per Geräte-ID (D8) und der „Erlauben“-Dialog für ungekoppelte Geräte sind entfernt: Sitzungen nur für gekoppelte Geräte, auf jedem Weg.
- **Sitzung**: „Code bei jeder Verbindung“ gilt jetzt für WLAN und iCloud (Code oder 12-h-Token). Abschaltbar – dann reicht der gekoppelte Schlüssel.
- **Koppeln** (WLAN und iCloud): Authenticator-Code (zuerst geprüft, damit Fremde keine Dialoge auslösen und nichts über den Mac erfahren) **und** Zahlenvergleich am Mac; im WLAN bestätigt auch das iPad die Zahl. Die Zahl hängt nicht nur von den Schlüsseln ab (sonst könnte ein Angreifer in Sekunden Schlüssel suchen, die auf beiden Bildschirmen dieselbe Zahl ergeben), sondern von frischen Zufallswerten: im WLAN Commit-dann-Aufdecken wie Bluetooth Secure Connections (`pairInfo` mit Commitment → `pairNonce` vom iPad → `pairReveal`), über iCloud ein Zufallswert des Macs, gewählt nach Eingang des Client-Schlüssels (ein anfragendes Gerät kann die Zahl nicht steuern; den Mac weist sein `host-<MacID>`-Record aus, den nur sein Ersteller schreiben kann). Nur ein Kopplungsdialog gleichzeitig. Gespeichert wird erst nach Zustimmung; eine schon gekoppelte ID mit anderem Schlüssel wird abgelehnt. Das ersetzt „Koppeln nur mit Code, ohne Person am Mac“ aus D13.
- **Code-Sperre** wächst: nach je 5 Fehlversuchen 1, 2, 4 … bis 60 min; Kopplungs- und Sitzungsversuche zählen getrennt, damit Fremde den Besitzer nicht aussperren.
- **Authenticator zurücksetzen** entkoppelt alle Geräte, verwirft Tokens und beendet die Sitzung.
*Verworfen*: TLS mit selbstsignierten Zertifikaten (Zertifikats-Pinning umständlicher als die vorhandenen Curve25519-Schlüssel), nur Klartext-Kanal + DTLS-Fingerprint-Prüfung (Geräte-ID und TURN-Zugang blieben lesbar), Koppeln nur per Code (ein abgefischter oder erratener Code hätte gereicht).

### D22 – Fernzugriff sichtbar machen, Mac-eigene Sperre respektieren (2026-10-30)
Nach dem zweiten Security-Review: Wer am Mac sitzt, soll Fernzugriff immer bemerken und beenden können, und MacRemote darf den Schutz von macOS nicht aushebeln.
- **Sichtbar**: Schild „Ferngesteuert von …“ über allen Fenstern mit „Trennen“, Mitteilung bei jedem Sitzungsstart, jeder Kopplung und bei einer Code-Sperre. **Protokoll** (Einstellungen › Geräte, `Application Support/MacRemote/security-log.json`, max. 200 Einträge): Sitzungen mit Weg und Art der Freigabe, Kopplungen, abgelehnte Versuche.
- **Sperre**: Während einer Sitzung hält nichts mehr den Bildschirm wach; Eingaben vom iPad zählen als Aktivität (wie lokale). Eine vergessene Sitzung lässt den Mac also wie gewohnt dimmen und sperren. Fehlt die Sitzungsinfo (Benutzerwechsel, Anmeldefenster), gilt der Mac als gesperrt.
- **„Code bei jeder Verbindung“** liegt im Schlüsselbund statt in UserDefaults – andere Programme können ihn nicht per `defaults write` abschalten.
- **Wake-on-LAN-Daten** nur bei WLAN-Sitzungen, auf dem iPad pro gekoppelter Mac-ID statt Name, geprüft (private IPv4, Broadcast im selben Netz, max. 4 Schnittstellen), beim Entkoppeln gelöscht, keine Adressen im Log.
- Hardened Runtime: anfangs nur im Release (D21); seit D30 auch im Debug-Build.
- **Nachträge** (Follow-ups aus dem Review): Eingabewerte vom Netz begrenzt, gedrückte Tasten/Maustasten beim Sitzungsende gelöst; Dateiangebote mit Grenzen (20 GB, Zwischenablage 50 MB, 4 parallel, freier Speicher, nie mehr als angekündigt); als vertraulich markierte Zwischenablage (nspasteboard.org) bleibt am Mac, auf dem iPad nur lokal mit 10 min Ablauf; WLAN: max. 2 offene Verbindungen pro Adresse; Relay: Fehler pro Datensatz werden geprüft, belegte Nummern übersprungen, Lücken nach 10 s übersprungen, `h-<stream>`-Datensatz („Kopf“) mit der nächsten Nummer, damit ein lange abwesender Empfänger aufholt (neuer Record-Typ `Head` – vor dem Release ins Production-Schema übernehmen).
- **Bewusst offen**: TURN-Zugangsdaten (seit D27: 8 h, gehen nur verschlüsselt an angemeldete Geräte); Bonjour-Einträge mit gleicher ID (ein Angreifer im WLAN kann den lokalen Weg stören, nicht übernehmen – iCloud bleibt); Sequenznummern in UserDefaults (Manipulation stört nur).
*Verworfen*: Schild aus der Aufnahme ausblenden (der Fernnutzer soll sehen, dass es angezeigt wird), Protokoll im Schlüsselbund (Größe; Manipulation durch lokale Schadsoftware ist hier nicht das Ziel).
**Geändert durch den Nutzer (2026-10-30):** Das Schild wird jetzt doch aus der Aufnahme ausgeblendet – auf dem iPad war es doppelt („ich steuere ja gerade“). Am Mac bleibt es unverändert sichtbar und trennbar; der Fernnutzer sieht es nicht mehr. Sicherheit für Personen am Mac unverändert.

### D7 – Swift 5 Sprachmodus (2026-10-25)
WebRTC-ObjC-API ist nicht `Sendable`-annotiert; Swift-6-Strict-Concurrency würde viel Rauschen erzeugen. Wechsel später möglich.

### D23 – Lokalisierung: Englisch im Code, Deutsch und Spanisch per String Catalog (2026-10-30)
Beide Apps in Deutsch, Englisch, Spanisch; alle anderen Sprachen bekommen Englisch.
- **Quellsprache Englisch** (`developmentLanguage: en`): Literale im Code englisch, heutige deutsche Texte wortgleich als `de` im Katalog. Fallback für andere Sprachen = Englisch; Übersetzer arbeiten aus dem Englischen; App Review sieht Englisch.
- **Ein String Catalog pro Bundle** (MacHost, RemoteClient, Kit über `Bundle.module`), Info.plist-Texte in `InfoPlist.xcstrings`.
- **Protokoll**: Meldungen vom Mac ans iPad (`denied`, `notice`, `info`) bekommen ein **optionales** Feld mit Schlüssel (`DenialReason`, `HostNotice`, tolerant decodiert, unbekannt → `.unknown`); das iPad formuliert in seiner Sprache, ältere Gegenstellen sehen weiter den Text des Macs. Neue Enum-Cases wären inkompatibel (WLAN trennt bei Decodierfehler).
- **Übersetzungen**: Claude schreibt Englisch und einen spanischen Entwurf (`needs_review`); der Nutzer prüft Englisch und Deutsch. Spanisch darf in TestFlight, in den App Store erst nach Prüfung durch einen Muttersprachler.
- Empfangsordner auf dem iPad heißt fest „MacRemote“ (alter „Vom Mac“ bleibt erhalten).
*Verworfen*: Deutsch als Quellsprache (Fallback Deutsch für alle), semantische Schlüssel überall (keine automatische Extraktion), Sprache des iPads im `hello` und Übersetzen am Mac.
Spec: `~/.claude/own-specs/MacRemote/localization-de-en-es.md`.

### D24 – Sichtschutz am Mac während der Fernsteuerung (2026-10-30)
Wunsch des Nutzers: Der Mac soll während einer Sitzung dunkel sein; „lokal sperren und trotzdem fernarbeiten“.
- Echtes Sperren geht nicht (dann zeigt auch der Stream den Sperrbildschirm). Stattdessen **Sichtschutz** (Einstellung, Standard an): schwarze Fenster über allen Bildschirmen mit Hinweis, Schild mit „Trennen“ darüber; beide aus der Aufnahme ausgelassen (`sharingType = .none` + `SCContentFilter excludingWindows`, zur Laufzeit per `updateContentFilter`). Der eingebaute Bildschirm geht dabei auf minimale Helligkeit (privates DisplayServices, Host ist außerhalb des App Store, D3).
- **Ohne Sichtschutz**: Weil Fern-Eingaben als Aktivität zählen (D22), würde der Mac nie dimmen – nach der Ruhezeit aus den Energieeinstellungen ohne *lokale* Eingabe dimmt der Host selbst auf Minimum, lokale Eingabe stellt zurück.
- **Lokal vs. fern**: Eingespeiste Ereignisse tragen eine Markierung (`eventSourceUserData`); ein Event-Monitor erkennt lokale Eingaben. Das unsichtbare Schild lässt Fern-Klicks durch (sonst träfe man blind „Trennen“), lokale Maus macht es wieder klickbar.
- Sicherheit für Personen am Mac: Sie sehen, *dass* ferngesteuert wird, und können trennen; Eingaben vor Ort bleiben möglich (kein Sperren der lokalen Tastatur/Maus).
- Beim Beenden des Hosts wird Helligkeit und Sichtschutz immer zurückgesetzt.
(Seit D31 nicht mehr Standard, sondern Option.)
*Verworfen*: lokale Eingaben blockieren (Person am Mac könnte nicht eingreifen, widerspricht D22), Bildschirm ausschalten (ScreenCaptureKit liefert dann nichts mehr), externe Monitore dimmen (DDC, unzuverlässig – der Sichtschutz deckt sie ab).

### D26 – Rechtstexte und Zustimmung vor der ersten Nutzung (2026-11-01)
Wunsch des Nutzers: klarstellen, dass er möglichst nicht haftet.
- Nutzungsbedingungen mit Haftungsbegrenzung und Datenschutzerklärung als Markdown im Kit (de maßgeblich, en, es), angezeigt in beiden Apps (`LegalDocumentView`). Ein vollständiger Haftungsausschluss ist in Deutschland unwirksam (§ 309 Nr. 7 BGB, ProdHaftG); die Texte begrenzen auf das Zulässige und setzen eine unentgeltliche Überlassung voraus.
- Zustimmung pro Gerät mit Versionsnummer (`LegalConsent.currentVersion`); eine neue Version fragt erneut.
- **Mac**: Willkommensfenster zeigt zuerst die Zustimmung; bis dahin lehnt der Host `hello` und Kopplungen (WLAN und iCloud) mit „Mac nicht bereit“ ab. **iPad**: Vollbild beim ersten Start, Texte im Menü „Mehr“.
- Status Entwurf, offene Punkte für die anwaltliche Prüfung in `docs/legal/README.md`.
*Verworfen*: Lizenztext im DMG (`hdiutil`-SLA ist veraltet und umständlich; die Zustimmung in der App reicht und deckt auch Updates ab), nur Apples Standard-EULA (gilt nicht für den Mac-Host außerhalb des App Store).

### D27 – Härtung vor der Veröffentlichung (2026-11-01)
Angreifer-Review der veröffentlichbaren Apps (Binaries zerlegt, öffentliche CloudKit-DB, WLAN, bösartige Gegenstelle). Kein Weg von außen ohne Freigabe + Code; behoben wurde, was Freigabe oder Sichtbarkeit aushöhlte:
- **MacRemotes eigene Fenster nur lokal**: Klicks, Scrollen und Tasten vom iPad auf Einstellungen, Authenticator-QR, Kopplungsdialog oder Menü werden verworfen (iPad bekommt `hostWindowsLocalOnly`); die ganze Host-App ist aus der Bildübertragung ausgeschlossen (`excludingApplications`). Ein einmal eingelassener Helfer kann so weder das Geheimnis lesen noch den Code abschalten noch heimlich koppeln.
- **Sichtschutz verdeckt nichts Wichtiges**: lokale Eingabe macht den Bildschirm immer wieder hell (mit Sichtschutz nach 60 s ohne lokale Eingabe dunkel) und das Schild 15 s lang sicher klickbar, egal was das iPad tut. Kopplungsdialog liegt über dem Sichtschutz.
- **Kopplungsdialog**: „Abbrechen“ ist Standard (Return/Escape), „Zahlen stimmen“ nur per Klick und erst nach 2 s, verfällt nach 120 s. Gerätenamen bereinigt (`DisplayName`: keine Steuer-/Richtungszeichen, max. 40 Zeichen).
- **Absturzsicher gegen bösartige Gegenstellen**: Sequenznummern begrenzt (`StreamCursor`), ICE-Server vom Mac nur Cloudflare-STUN/TURN und nur auf dem iPad, Sitzungs-Nachrichten nur vom eigenen Gerät.
- **iCloud-Missbrauch**: höchstens 10 Kopplungsanfragen pro 10 min werden bearbeitet, Antworten erst nach gültigem Code, keine Kopf-Datensätze für Kopplungsantworten. Rest ist Betrieb: Security Roles und Telemetrie in der CloudKit Console (`docs/RELEASE.md`).
- **Protokoll sichtbar** (Einstellungen › Geräte); abgelehnte Versuche verdrängen nie Sitzungen/Kopplungen. Code-Sperre und zuletzt benutzter Code überstehen Neustarts (Schlüsselbund).
- Klein: TURN 8 h, Quarantäne-Flag für empfangene Dateien, Zwischendateien werden gelöscht, Release-Skript prüft Hardened Runtime / kein `get-task-allow` / Push production.
- Folge: Der Fernnutzer sieht das Menü von MacRemote Host nicht mehr und kann darüber keine Dateien vom Mac ans iPad schicken – das macht die Person am Mac (Menü › Dateien senden) oder per Teilen am iPad.
- **Restrisiken**: Ein eingelassener Fernnutzer kann über andere Programme (Terminal: `defaults`, `security`, AppleScript mit Bedienungshilfen-Recht) weiterhin alles, was der angemeldete Nutzer kann – der Filter betrifft nur Klicks in MacRemotes eigene Fenster; Fernzugriff bleibt Vertrauenssache. Wer die MacRemote-ID kennt, kann mit 10 entschlüsselbaren Anfragen pro 10 min die Kopplung über iCloud blockieren (WLAN-Kopplung geht weiter). Kopplung im WLAN schickt den Code an den antwortenden Mac – ein falscher Mac kann ihn abgreifen, scheitert dann aber am Zahlenvergleich mit Commit/Aufdecken (sauber nur mit PAKE lösbar). `host-<MacID>` zeigt die Online-Zeit jedem, der die ID kennt (den Mac-Namen nicht mehr, D33). Massenhaft Records in der Public DB lassen sich nur betrieblich begrenzen. Ein WLAN-Angreifer kann den lokalen Weg stören (iCloud bleibt).
*Verworfen*: PAKE (SPAKE2) für die WLAN-Kopplung (keine CryptoKit-Unterstützung, Eigenbau riskanter als der Gewinn), eingehende Fenster-Klicks des iPads per Event-Tap filtern (Eingaben entstehen ohnehin im Host – dort zu prüfen ist einfacher).

### D25 – Sprachumschalter in den Apps (2026-11-01)
Wunsch des Nutzers: Sprache in beiden Apps umschaltbar, nicht nur über das System.
- **Mac**: Auswahl „Sprache“ in Einstellungen › Allgemein (Wie System / English / Deutsch / Español, Namen jeweils in der eigenen Sprache). Gespeichert als `AppleLanguages` in den Defaults der App – dieselbe Einstellung wie Systemeinstellungen › Sprache & Region › Apps. Wirkt nach Neustart; die App fragt „Jetzt neu starten“ und startet sich über ein kleines Shell-Skript neu, das auf das Ende des alten Prozesses wartet (normales Beenden, damit iPads die Offline-Meldung bekommen).
- **iPad**: Globus-Knopf in der Mac-Liste öffnet die Einstellungen (`openSettingsURLString`), dort MacRemote › Sprache. iOS erlaubt keinen Sprachwechsel zur Laufzeit, private Einstellungs-URLs würden im Review abgelehnt. Im Simulator landet ein Kaltstart von Einstellungen auf „Allgemein“; auf dem Gerät noch prüfen.
*Verworfen*: Sprache zur Laufzeit ohne Neustart umschalten (eigenes Bundle-Laden, betrifft nicht System-Texte und Info.plist), `AppleLanguages` auf dem iPad selbst setzen (wirkt erst nach Neustart, den die App nicht auslösen darf).

### D21 – Release-Weg: Skripte, Hardened Runtime nur im Release (2026-10-30)
- Mac-Host: `scripts/release-mac.sh` (Archiv → Export Developer ID → Notarisierung + Stapeln der App → signiertes, notarisiertes DMG). iOS: `scripts/release-ios.sh` (Archiv → Upload zu App Store Connect). Ablauf und Einrichtung in `docs/RELEASE.md`.
- Hardened Runtime nur in der Release-Konfiguration: Pflicht für die Notarisierung; Debug bleibt unverändert, damit laufende Tests und Rechte nicht gestört werden. WebRTC.framework wird beim Archivieren mit dem eigenen Team signiert, daher keine Ausnahme für Library Validation nötig.
- Entitlements bleiben auf `development`: Der Export setzt Push auf `production` und CloudKit auf Production (`iCloudContainerEnvironment` in den ExportOptions). Eigene Release-Entitlements würden mit dem Entwicklungsprofil beim Archivieren kollidieren.
- Build-Nummer aus Datum/Uhrzeit, damit jeder Upload höher ist, ohne Datei-Änderung.
- `ITSAppUsesNonExemptEncryption = false`: nur Standardverschlüsselung (DTLS, ChaChaPoly, Curve25519).
*Verworfen*: Fastlane (zusätzliche Ruby-Abhängigkeit für zwei Befehle), Mac App Store (D3).

### D28 – Windows-Client: Tauri, portabel oder Installer ohne Adminrechte und ohne Pflicht-Signatur (2026-12-04)
Wunsch des Nutzers: von Windows auf den Mac zugreifen. Die Windows-Version soll entweder portabel laufen oder sich installieren lassen, ohne großen Aufwand mit Signaturen. Beide Wege soll es geben.
- **Technik**: Tauri 2 (Rust + WebView2). WebRTC, H.264-Bild und DataChannels liefert Chromium/WebView2. Bonjour, Handshake, Kopplung, Schlüssel und Dateien laufen in Rust. Die Exe ist etwa 6 MB groß (Setup 2,2 MB). Der Mac-Host bleibt unverändert; Protokoll und Krypto werden byte-genau nachgebaut und mit Testvektoren aus dem Swift-Kit geprüft.
- **Portabel**: `MacRemote-<Version>-Portable.zip` mit `MacRemote.exe` und einer leeren Datei `portable`. Liegt diese Datei neben der Exe, speichert die App alles in `data\` daneben, sonst in `%APPDATA%\MacRemote`. Kein Eintrag in der Registry, keine Adminrechte.
- **Installer**: `MacRemote-<Version>-Setup.exe` (NSIS), Installation nur für den aktuellen Nutzer nach `%LOCALAPPDATA%\Programs\MacRemote`: ohne Adminrechte und ohne UAC-Abfrage, mit Startmenü-Eintrag und Deinstallation über „Apps“. Fehlt WebView2 (selten, nur ältere Windows-10-Installationen), lädt der Installer es nach. Die portable Version zeigt dann nur einen Hinweis mit Link.
- **Schlüssel**: Geräteschlüssel, gekoppelte Macs und Sitzungs-Tokens werden per DPAPI (aktueller Windows-Nutzer) verschlüsselt, auch in der portablen Version. Ein verlorener USB-Stick öffnet also keinen Mac; auf einem anderen PC oder unter einem anderen Nutzer muss man neu koppeln. Das ist gewollt.
- **Ohne Signatur**: Standard ist keine Authenticode-Signatur. Folge: SmartScreen meldet einmal pro Version „Der Computer wurde durch Windows geschützt“, dann „Weitere Informationen › Trotzdem ausführen“. Bei der ZIP vorher Rechtsklick › Eigenschaften › „Zulassen“, dann fehlt die Warnung. Neben den Downloads stehen SHA-256-Prüfsummen. Anleitung in `docs/WINDOWS.md`.
- **Später optional**: Azure Trusted Signing (etwa 10 $/Monat) als zusätzlicher Schritt im Build, ohne sonstige Änderung. Updates über den Tauri-Updater; der prüft eine eigene, kostenlose minisign-Signatur, kein Zertifikat.
- **Reihenfolge**: zuerst WLAN (Bonjour + `LANHandshake`), dann Internet.
- **Internet über Apple-ID** (Entscheidung Nutzer, 2026-12-04, kein Cloudflare-Account): Der Windows-Client spricht dasselbe Relay wie das iPad, über CloudKit Web Services (HTTPS, `api.apple-cloudkit.com`). Auf dem Windows-PC muss dafür **nichts zusätzlich installiert** sein, also kein „iCloud für Windows“. Nötig sind eine Apple-ID mit Zwei-Faktor-Anmeldung (jede, nicht zwingend die des Macs; die Public DB gehört keinem Nutzer) und ein API-Token für den Container. Den legt **einmal der Entwickler** in der CloudKit Console an; er wird fest in die App eingebaut, wie die Container-ID in der iPad-App. Er ist kein Geheimnis (wie bei CloudKit JS auf Webseiten), die Rechte regeln die Security Roles. Endnutzer richten nichts ein, sie melden sich nur an (Klarstellung für den Nutzer, 2026-12-04). Die Anmeldung läuft einmal in einem WebView2-Fenster auf der Apple-Seite. Das zurückgegebene `ckWebAuthToken` wird per DPAPI gespeichert. Ob Apples Anmeldung im eingebetteten Fenster sauber durchläuft und wie lange das Token hält, prüft Aufgabe 25 zuerst, mit dem Windows-11-PC des Nutzers.
- **Umsetzung (2026-12-04)**:
  - Build vom Mac aus per Cross-Build mit Target `x86_64-pc-windows-gnu` (mingw-w64) und Homebrew-`makensis`, Skript `scripts/release-windows.sh`. Weder cargo-xwin noch ein Windows-Runner nötig. Beim gnu-Target liegt `WebView2Loader.dll` neben der Exe; Setup und ZIP enthalten sie.
  - Arbeitsteilung: Die Oberfläche (HTML/JS) macht WebRTC und Eingabe. Rust prüft jede Signalisierungsnachricht der Oberfläche: Nur `answer` und `candidate` dürfen raus, und ICE-Server kommen nur von Cloudflare.
  - Doppelklick: Der Client sendet `click(button, count)` mit der Klickzahl von Windows. Der Mac-Host bleibt unverändert.
  - Der Windows-Zeiger ist über dem Bild ausgeblendet, weil der Mac seinen Zeiger selbst ins Video zeichnet.
*Verworfen*: Cloudflare Worker als Relay (kein Account gewünscht, eigener Dienst gegen D2), Electron (etwa 100 MB, sonst gleichwertig), MSI und Installation für alle Nutzer (braucht Adminrechte), MSIX (geht nur signiert bzw. mit importiertem Zertifikat), selbstsigniertes Zertifikat (hilft Fremden nicht, Import braucht Adminrechte), C#/.NET mit SIPSorcery + FFmpeg (Video-Weg deutlich aufwendiger), reiner Browser-Client (kein Bonjour, kein TCP im WLAN).

### D29 – Open Source (MIT) und Windows-Signatur über SignPath Foundation (2026-12-07)
Entscheidung des Nutzers: Das Repo wird öffentlich unter der MIT-Lizenz; die Windows-Dateien werden kostenlos von SignPath Foundation signiert.
- **Grund**: Firmen-PCs und Smart App Control blockieren unsignierte Apps. Ein eigenes Zertifikat (OV etwa 200–400 €/Jahr, Azure Trusted Signing etwa 10 $/Monat) kostet Geld; SignPath Foundation ist für Open-Source-Projekte kostenlos. Ein Apple-Zertifikat taugt dafür nicht (Windows vertraut der Apple-CA nicht, Apples Lizenz erlaubt es nicht).
- **Folgen**: Herausgeber in Windows ist „SignPath Foundation“, nicht der Entwickler. Signiert wird nur, was GitHub Actions auf GitHub-Runnern aus diesem Repo baut (`.github/workflows/windows-release.yml`); jede Signatur gibt der Nutzer bei SignPath von Hand frei. README enthält die geforderte „Code signing policy“. Nutzungsbedingungen Ziffer 3 verweisen auf die MIT-Lizenz; der Name ist nicht Teil der Lizenz (Bitte in README und Ziffer 3, veränderte Versionen anders zu nennen; `LICENSE` bleibt der reine MIT-Text); das Symbol steht unter MIT, weil SignPath Open Source für alle Bestandteile verlangt.
- **Sicherheit**: Der Schutz beruht auf Schlüsseln, Authenticator-Code und Freigabe am Mac, nicht auf geheimem Code. Der CloudKit-Token liegt als Actions-Secret im Repo-Konto und steckt ohnehin in jeder Exe.
- **Freigabe** (Entscheidung Nutzer, 2026-12-08, geändert am selben Tag nach dem Review): Die Umgebung `release` gibt nur der Nutzer selbst frei; kein Agent erteilt diese Freigabe, auch nicht auf Wunsch im Chat, und kein Agent-Token hat Release-Rechte. Einstellungen bei GitHub (setzt der Nutzer): der Nutzer als Pflicht-Reviewer der Umgebung, Ruleset für `v*`-Tags. „Prevent self-review“ hilft erst mit einem zweiten Reviewer; als einziger Reviewer würde sich der Nutzer damit bei eigenen Tags selbst aussperren. Grund für die Änderung: Die Agent-Freigabe hob die einzige menschliche Sperre auf, die GitHub vor `publish` erzwingt. Zusätzlich bricht der Workflow bei jedem Tag ohne Signatur ab, und `publish` läuft nur nach bestandener Prüfung auf die Signatur von SignPath Foundation; eine Variable zum Abschalten gibt es nicht mehr (früher `ALLOW_UNSIGNED_RELEASE`, nur für v0.1.0). Jede Signatur gibt der Nutzer bei SignPath selbst frei. Restrisiko: Ein Admin-Token auf diesem Mac könnte Tags und Workflow ändern; Agents bekommen deshalb keinen Token mit Admin- oder Release-Rechten.
- **Build**: Der Release-Build läuft auf `windows-2025` (MSVC statt mingw); `scripts/release-windows.sh` bleibt für schnelle lokale Builds. Ablauf: Exe bauen → signieren → in das NSIS-Setup packen → Setup signieren → portable ZIP aus der signierten Exe.
- **Alternativen**: unsigniert bleiben (SmartScreen-Hinweis, auf Firmen-PCs blockiert); Azure Trusted Signing (Closed Source möglich, Kosten); Certum Open-Source-Zertifikat (günstig, aber Hardware/Cloud-Schlüssel und eigene Verwaltung).


### D30 – Debug-Host als eigene App „MacRemote Host Dev“ (2026-12-08)
Der Debug-Build des Mac-Hosts hat die Bundle-ID `com.felixbaumann.macremote.host.dev` und heißt „MacRemote Host Dev“; Release bleibt `com.felixbaumann.macremote.host`.
- **Grund**: macOS speichert Bildschirmaufnahme und Bedienungshilfen pro Bundle-ID und Signatur. Teilten sich Debug (Apple Development) und Release (Developer ID) die ID, verwarf jeder Wechsel die Freigaben. Die Developer-ID-Signatur ist teambasiert und bleibt über Updates gleich, die Freigabe also auch.
- **Folgen**: Die Dev-App braucht einmal eigene Freigaben und eine eigene Kopplung (eigener Schlüsselbund-Eintrag). Weil sie die Freigaben jetzt behält, läuft auch Debug mit Hardened Runtime: Fremde Bibliotheken lassen sich nicht mehr einschleusen. Ein Debugger darf über `get-task-allow` aber weiter andocken, also kann ein anderes Programm desselben Nutzers bei aktivierten Entwicklerwerkzeugen Code in der Dev-App ausführen und deren Freigaben nutzen. Bewusst in Kauf genommen für Entwickler-Macs; die Dev-App nur zum Testen laufen lassen und ihre Freigaben entfernen, wenn länger nicht entwickelt wird. Jede App führt ihr eigenes Sicherheitsprotokoll (`security-log.json` für Release, `security-log-<Bundle-ID>.json` sonst), weil das Siegel im Schlüsselbund der jeweiligen App liegt. Der Name in Finder und Datenschutz-Liste kommt aus `PRODUCT_NAME`, nicht aus dem String-Katalog. Debug spricht CloudKit development, Release production; Clients müssen zur selben Umgebung passen.
- **Alternativen**: eine ID für beide (Freigaben gehen bei jedem Wechsel verloren); nur Release testen (langsame Notarisierung pro Änderung).

### D31 – Co-Modus als Standard statt Sichtschutz (2026-12-08)
Wunsch des Nutzers: Der schwarze Bildschirm am Mac während der Sitzung gefällt nicht; lieber gleichzeitig am Gerät arbeiten, nur ein Hinweis oben rechts.
- Standard ist jetzt **„Gemeinsam arbeiten“**: Bildschirm bleibt sichtbar und bedienbar, nur das Schild oben rechts (Gerät, Weg, „Trennen“). Der Sichtschutz aus D24 bleibt als Option „Bildschirm verdecken“.
- Neuer Schlüssel `coversScreenD31` (Standard aus), damit alte Installationen nicht beim früheren Standard bleiben.
- Lokale und ferne Eingaben teilen sich Maus und Tastatur (ein Zeiger); das ist bei Co-Arbeit gewollt. Schild-Logik (durchlässig bei Fern-Maus, klickbar nach lokaler Eingabe, D24/D27) bleibt.
*Verworfen*: halbtransparenter Vorhang (schützt nichts und stört trotzdem beim Arbeiten), zweiter Zeiger für die Ferneingabe (macOS kennt nur einen Systemzeiger).

### D32 – Alle Richtungen: Mac und Windows als Host, Mac, Windows und iOS als Client (2026-12-08)
Wunsch des Nutzers: Mac → Windows, Windows → Mac, Windows → Windows, Mac → Mac, iOS → alles. Hebt das Nicht-Ziel „Windows als Host“ auf.
| Client ↓ / Host → | Mac | Windows |
|---|---|---|
| iPad/iPhone | M1–M5 (fertig/offen) | M8 |
| Windows | M6 | M8 |
| Mac | M7 | M7 + M8 |
- **Protokoll bleibt v1** (`docs/PROTOCOL.md`). `MacKeyCode` bleibt das Tastenformat auf der Leitung; ein Windows-Host rechnet es in Scancodes/Virtual-Keys um. Neu: der Host meldet seine Plattform (`mac`/`windows`) im Handshake (zusätzliches optionales Feld, alte Clients ignorieren es), damit Clients Kürzel passend belegen (⌘ ↔ Strg). Bonjour-Typ `_macremote._tcp` und CloudKit-Record `host-<ID>` gelten für beide Host-Arten.
- **Mac-Client (M7)**: eigenes Ziel `MacClient`, das die Quellen von `RemoteClient` mitbaut (Startseite, Kopplung, `SessionController`, Statuskarten, String-Katalog); nur iOS-Ansichten liegen in `RemoteClient/iOS/`, Mac-Ansichten in `MacClient/`. Gleiche Bundle-ID wie die iPad-App (Universal Purchase: ein App-Store-Eintrag, gleiche CloudKit-Rechte). Sandbox an, empfangene Dateien in Downloads › MacRemote. ⌘-Kürzel gehen an den Host, solange das Bild den Fokus hat (auch ⌘Q); ⌘-Tab/⌘-Leertaste nimmt macOS vorher weg, dafür gibt es das Menü „Tasten“ (ein Event-Tap bräuchte Bedienungshilfen und geht in der Sandbox nicht).
- **Windows-Host (M8)**: Teil der bestehenden Tauri-App in `WindowsClient/` (eine Windows-App für beide Rollen, Kopplung/Relay/DPAPI/Signatur werden geteilt). Aufnahme (Windows.Graphics.Capture), Eingabe (`SendInput`), Fenster-Ausschluss (`WDA_EXCLUDEFROMCAPTURE`) in Rust. Ob WebRTC im WebView2 (`getDisplayMedia`) oder nativ in Rust läuft, klärt zuerst ein Machbarkeitstest: `getDisplayMedia` braucht pro Sitzung eine Auswahl vor Ort, unbeaufsichtigter Zugriff wäre damit unmöglich.
- **Stufe 1 ohne Adminrechte**: Der Windows-Host läuft als Nutzer-App (wie D28). Folge: UAC-Abfragen, Sperr- und Anmeldebildschirm sind nicht sichtbar bzw. bedienbar (gleiche Grenze wie heute beim Mac). Ein SYSTEM-Dienst dafür (M9) braucht Adminrechte bei der Installation und wird getrennt entschieden.
- **Reihenfolge**: M6 fertig (Windows-Code erprobt) → M7 Mac-Client (günstig, viel Wiederverwendung) → M8 Windows-Host.
- **Neuer Produktname** (Nutzer, 2026-12-08): beschlossen, die Auswahl folgt später. „MacRemote“ passt nicht mehr, sobald Windows Host ist.
*Alternativen*: eigener Windows-Host in C#/.NET (zweite Windows-Codebasis, nichts geteilt mit dem Client); iOS-App auf dem Mac („Designed for iPad“) statt eigenem macOS-Ziel (kein Abfangen von ⌘-Tab, Zeiger, Menüs schlecht); neues plattformneutrales Tastenformat (bricht alle Clients ohne Nutzen).

### D33 – Mac-Name nicht im öffentlichen `host-`-Record (2026-12-08)
- **Entscheidung:** `host-<MacID>` trägt als `name` immer den Platzhalter „Mac“. Den echten Namen schickt der Mac versiegelt im Feld `hostName` des Relay-Umschlags, nur mit `pairReveal` und `accepted` der Kopplung, also erst nach geprüftem Authenticator-Code, nie mit `denied`.
- **Grund:** Der Record ist mit dem öffentlichen API-Token (in der Windows-Exe, Repo öffentlich) für jeden lesbar, der die MacRemote-ID kennt; Mac-Namen enthalten oft den Namen der Person.
- **Kompatibel:** `name` bleibt Pflichtfeld mit Platzhalter, ältere Clients finden den Mac weiter (zeigen dann „Mac“). Ältere Macs schicken kein `hostName`, neue Clients nehmen dann `name`. Bestehende Kopplungen behalten ihren gespeicherten Namen.
- **Alternativen:** Namen mit einem Schlüssel aller gekoppelten Geräte verschlüsseln (neuer Gruppenschlüssel, Verteilung, Rotation – zu viel für einen Anzeigenamen); Feld ganz weglassen (bricht ältere Clients).
- **Rest:** Online-Zeit und Geräte-ID bleiben öffentlich für jeden mit der ID (nötig zum Finden).

### D34 – Windows-Host nativ und unbeaufsichtigt (2026-12-08, ergänzt D32)
- **Entscheidung:** Der Windows-Host nimmt das Bild nativ in Rust auf, ohne WebView2: DXGI Desktop Duplication des Hauptmonitors (Mauszeiger eingezeichnet) → BGRA→NV12 (BT.709, begrenzter Bereich) → H.264 über den Media-Foundation-Encoder von Windows (Baseline, CBR, niedrige Latenz, keine B-Frames, Keyframe auf PLI/FIR) → webrtc-rs 0.21 (Video-Track + Datenkanäle `control`/`files`, Trickle-ICE). Läuft im Tauri-Plugin `host`, das Kopplung, Authenticator, Sitzungs-Token und Bonjour bereits bündelt; das eigene Fenster ist per `WDA_EXCLUDEFROMCAPTURE` aus dem Bild.
- **Grund:** Nutzer: „hauptsache am ende kommt unbeaufsichtigt raus“. `getDisplayMedia` (Stufe 1 in D32) verlangt pro Sitzung eine Auswahl am PC und entfällt damit. Media Foundation bringt den Codec mit (keine eigene H.264-Lizenz, keine zusätzliche DLL).
- **Grenzen:** zunächst nur Hauptmonitor, Software-Encoder, eingehende Datenkanal-Nachrichten höchstens 16 KiB (webrtc-rs). Admin-/Sperrbildschirm weiter M9.
- **Entwickeln auf dem Mac:** Die Windows-App läuft für Kopplungstests auch auf dem Mac (ohne Bild). `scripts/run-windows-app-on-mac.sh` signiert sie mit dem Apple-Development-Zertifikat des Teams und der Kennung `com.felixbaumann.macremote.windows`, damit macOS die Firewall-Freigabe nicht bei jedem Build neu verlangt (ad-hoc-Signaturen ändern sich mit jedem Build).
- **Alternativen:** WebView2 mit `getDisplayMedia` (nicht unbeaufsichtigt); Windows.Graphics.Capture (gelber Rahmen, ab Windows 10 2004 ohne Rahmen nur mit Zusatzrecht; DXGI reicht für den Hauptmonitor); eigenes libwebrtc einbinden (großer Build, C++-Toolchain).
