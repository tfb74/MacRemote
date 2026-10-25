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

### D8 – „Immer erlauben“ per Geräte-ID (2026-10-25)
Client sendet im `hello` eine pro Installation zufällige UUID; der Host merkt sich vertraute IDs in UserDefaults und fragt dann nicht mehr. Bewusst schwach: im LAN-Signaling unverschlüsselt und damit kopierbar. Ab M2 ersetzt durch CloudKit Private DB (nur eigene Apple-ID) bzw. kryptografisches Pairing.
*Verworfen*: jede Verbindung bestätigen (macht autonomes Testen unmöglich), Gerätename als Kennung (trivial fälschbar).

### D9 – Signierung mit privatem Team (2026-10-25)
Team `87G432SJNY` (felix@baumannheim.de), Host manuell mit „Apple Development“ signiert. Grund: Ad-hoc-Signatur ändert sich bei jedem Build, macOS vergisst dann Bildschirmaufnahme/Bedienungshilfen.

### D7 – Swift 5 Sprachmodus (2026-10-25)
WebRTC-ObjC-API ist nicht `Sendable`-annotiert; Swift-6-Strict-Concurrency würde viel Rauschen erzeugen. Wechsel später möglich.
