# MacRemote-Protokoll (Version 1)

Beschreibung für Clients, die nicht das Swift-Kit benutzen (M6, Windows, D28). Maßgeblich ist der Code im Kit; jede Byte-Folge hier ist in **`Packages/MacRemoteKit/TestVectors/protocol-v1.json`** mit festen Eingaben vorgerechnet. `ProtocolVectorTests` prüft, dass das Kit die Datei weiter erfüllt; eine neue Implementierung muss dieselben Werte liefern.

Vektoren nur bei einer gewollten Protokolländerung neu erzeugen: `MACREMOTE_WRITE_VECTORS=1 swift test --filter ProtocolVectorTests` (im Kit-Ordner), dann Version hochzählen.

## 1. Überblick

| Schicht | WLAN | Internet |
|---|---|---|
| Finden | Bonjour `_macremote._tcp`, TXT `id` | CloudKit-Record `host-<MacID>` |
| Signaling | TCP, verschlüsselte Frames (§3) | CloudKit Public DB, versiegelte Records (§6) |
| Sitzung | WebRTC: H.264-Video, DataChannels `control` und `files` (§5) | gleich, ggf. über TURN |

Der Mac (Host) stellt das WebRTC-Offer, der Client antwortet. Alle Nachrichten sind JSON (§4).

### Identitäten
- **Geräteschlüssel**: ein Curve25519-Schlüsselpaar (X25519) pro Installation, dauerhaft. Der öffentliche Schlüssel (32 Bytes, roh) ist die eigentliche Identität. Derselbe Schlüssel gilt für WLAN und Relay.
- **Geräte-ID** (`deviceID`): UUID als Text in Großbuchstaben, z. B. `A2D4F6E8-1B3C-4D5E-8F70-9A1B2C3D4E5F`, pro Installation. Nur ein Name, keine Sicherheit.
- **MacRemote-ID** (`macID`): 8 Zeichen aus `ABCDEFGHJKLMNPQRSTUVWXYZ23456789` (ohne 0/O/1/I), angezeigt als `ABCD-2345`. Eingaben werden normalisiert: Großbuchstaben, alles außerhalb des Alphabets entfernen, dann müssen genau 8 Zeichen übrig sein (Vektoren: `pairingCodes`).

### Bausteine
- X25519 (RFC 7748). Ein Ergebnis aus lauter Nullbytes (Schlüssel niedriger Ordnung) wird abgelehnt.
- HKDF-SHA256 (RFC 5869), ChaCha20-Poly1305 (RFC 8439, 12-Byte-Nonce, 16-Byte-Tag), SHA-256, HMAC-SHA256, HMAC-SHA1 (nur TOTP).

## 2. WLAN: Finden

Der Mac meldet sich per Bonjour als `_macremote._tcp` an, Dienstname = Mac-Name, TXT-Eintrag `id` = Geräte-ID des Macs. Der Eintrag ist fälschbar: Erst der Handshake beweist, dass der gekoppelte Mac antwortet. Zuordnung zu einem gekoppelten Mac nur über `id`, nie über den Namen.

## 3. WLAN: Verbindung, Handshake, Frames

TCP zum Bonjour-Dienst. Jeder Frame ist `Länge (UInt32, Big Endian) ‖ Inhalt`; erlaubt sind 1 … 262 144 Bytes. Ein anderer Wert beendet die Verbindung. Der Handshake muss in 10 s fertig sein.

### Handshake (3 Nachrichten, ähnlich Noise)
Bezeichnungen: `ce/cE` Client-Ephemeral privat/öffentlich, `ci/cI` Client-Identität, `he/hE` Host-Ephemeral, `hi/hI` Host-Identität. `salt = "macremote-lan-v1"` (ASCII).

1. **Client → Host**: `cE` (32 Bytes).
2. **Host → Client**: `hE ‖ hI` (64 Bytes). Ist der Mac schon gekoppelt, muss `hI` der gespeicherte Schlüssel sein, sonst Abbruch („falscher Mac“). Nur beim Koppeln ist jeder Schlüssel erlaubt.
3. **Client → Host**: `ChaChaPoly(staticKey, nonce = 12 × 0x00, klartext = cI, aad = transcript)`, also 32 + 16 = 48 Bytes, Ciphertext ‖ Tag.

```
transcript = cE ‖ hE ‖ hI
ee = X25519(ce, hE)        es = X25519(ce, hI)        se = X25519(ci, hE)
staticKey  = HKDF(ikm = ee ‖ es,      salt, info = transcript,       32)
keys       = HKDF(ikm = ee ‖ es ‖ se, salt, info = transcript ‖ cI,  64)
Client: senden = keys[0..32], empfangen = keys[32..64]   (Host umgekehrt)
```
Der Host rechnet `es` als `X25519(hi, cE)` und `se` als `X25519(he, cI)`.

### Frames nach dem Handshake
Inhalt = `ChaChaPoly(key, nonce, json)` als Ciphertext ‖ Tag, ohne AAD. Nonce = 4 Nullbytes ‖ Zähler (UInt64, Big Endian), getrennt je Richtung, beginnend bei 0. Ein Frame, der nicht aufgeht, beendet die Verbindung; nichts wird übersprungen. Der Inhalt ist eine `SignalMessage` (§4).

Vektoren: `lanHandshake` (Nachrichten, Schlüssel, zwei Client-Frames, ein Host-Frame, jeweils auch mit Längenpräfix als `wire`).

## 4. JSON-Format der Nachrichten

Swift-`Codable`-Regeln, die jeder Client nachbauen muss:
- Ein Fall wird zu einem Objekt mit **einem** Schlüssel, dem Fallnamen: `{"accepted":{}}`.
- Benannte Werte stehen unter ihrem Namen, unbenannte unter `_0`, `_1` …: `{"pointerMove":{"x":0.25,"y":0.75}}`, `{"sessionToken":{"_0":"…"}}`.
- Optionale Werte fehlen, wenn sie leer sind (kein `null` senden, aber `null` beim Lesen tolerieren).
- Bytes (`Data`) als Base64 mit Padding. UUIDs als Text in Großbuchstaben. Datum als Zahl: **Sekunden seit 2001-01-01 00:00 UTC** (Unix-Zeit − 978 307 200).
- **Die Reihenfolge der Schlüssel ist nicht festgelegt** (Swift schreibt sie nicht stabil). JSON immer parsen, nie Bytes vergleichen.
- Unbekannte Fälle ignorieren bzw. die Verbindung sauber beenden; bei `denied.key`, `notice.key` und `info.key` gibt es `{"id":"…", …}` mit Fallback auf den mitgeschickten Text (D23).

Alle Fälle stehen mit Beispiel in den Vektoren unter `messages` (Kanal `signaling`, `control`, `files`). Kurzfassung:

**Signaling** (`SignalMessage`): `hello{deviceName, deviceID, code?}`, `accepted{platform?}`, `rejected`, `codeRequired`, `denied{reason, key?}`, `sessionToken{_0}`, `offer{sdp}`, `answer{sdp}`, `candidate{sdp, sdpMLineIndex, sdpMid?}`, `bye`, `pairRequest{deviceName, deviceID, publicKey, code}`, `pairInfo{deviceID, name, publicKey, macID, commitment}`, `pairNonce{_0}`, `pairReveal{_0}`, `pairConfirmed`, `iceConfig{servers[{urls, username?, credential?}], relayOnly}`.

**Steuerung** (`ControlMessage`, Kanal `control`): Host → Client `displays{_0:[{id, name, width, height}], activeID}`, `cursorPosition{x, y}`, `notice{_0, key?}`, `info{_0, key?}`, `textFocus{_0}`, `wakeInfo{_0:{interfaces[{macAddress, ipv4, broadcast?}]}}`, `screenLocked{_0}`; beide Richtungen `clipboard{_0}` (max. 100 000 Zeichen); Client → Host `selectDisplay{_0}`, `pointerMove{x, y}`, `mouseButton{_0: "left"|"right", isDown}`, `click{_0, count}`, `scroll{dx, dy}`, `key{code, isDown, modifiers}`, `text{_0}`, `videoLimits{_0:{maxFramesPerSecond, maxPixelDimension, maxBitrateKbps, isPaused}}`.
- Zeigerkoordinaten sind auf 0…1 des aktiven Displays normiert.
- `key.code` ist ein macOS-Tastencode (Carbon `kVK_*`), positionsbezogen: Der Mac wendet sein eigenes Tastaturlayout an. `modifiers` ist eine Bitmaske: Shift 1, Control 2, Option 4, Command 8. Tabelle USB-HID-Usage → Mac-Code: Vektoren `hidToMacKeyCode` (Windows: Scancode → HID → Mac).

## 5. Sitzungsaufbau

### Anmelden (`hello`)
1. Client sendet `hello`. `code` ist leer, ein 6-stelliger Authenticator-Code oder `t:<Token>` (Sitzungs-Token aus einer früheren Sitzung).
2. Host antwortet `accepted{platform}` (`"mac"` oder `"windows"`, D32; fehlt das Feld, ist es ein Mac; unbekannte Werte nicht ablehnen), `codeRequired` (dann schließt er; mit Code neu verbinden), `denied{reason, key}` oder `rejected`. Nach einer Anmeldung mit Code oder direkt nach dem Koppeln schickt er zusätzlich `sessionToken` (gilt 12 h, nur für diese Geräte-ID, nur im Speicher des Macs).
3. Host sendet ggf. `iceConfig` (Client muss die Server übernehmen, **bevor** das Offer kommt; nur STUN/TURN unter `cloudflare.com` annehmen, max. 4 Server × 8 URLs), dann `offer`. Client antwortet `answer`. Im WLAN folgen einzelne `candidate`s (Trickle-ICE); über das Relay steckt alles in der SDP (Sammeln bis fertig, höchstens 3 s).
4. `bye` beendet die Sitzung von beiden Seiten.

### Koppeln im WLAN (D14, D20)
Über die verschlüsselte Verbindung, `expectedHostKey` noch leer:
1. Client → `pairRequest{deviceName, deviceID, publicKey = cI, code}`. `publicKey` muss der Schlüssel aus dem Handshake sein.
2. Host prüft den Code, dann → `pairInfo{deviceID, name, publicKey = hI, macID, commitment}` mit `commitment = SHA256("commit-v1" ‖ hI ‖ cI ‖ hostNonce)`. `publicKey` muss `hI` aus dem Handshake sein.
3. Client → `pairNonce{clientNonce}` (32 Zufallsbytes, erst nach dem Commitment).
4. Host → `pairReveal{hostNonce}`. Client prüft das Commitment, sonst Abbruch.
5. Beide zeigen `comparisonCode(nonces = clientNonce ‖ hostNonce)`; wer zustimmt, sendet `pairConfirmed`. Der Host speichert erst, wenn beide zugestimmt haben, und antwortet `pairConfirmed`. Danach sendet der Client direkt `hello` (ohne Code; die Kopplung zählt als Anmeldung).

```
comparisonCode = SHA256("compare-v2" ‖ hI ‖ cI ‖ nonces)
                 → erste 4 Bytes als UInt32 (Big Endian) mod 1 000 000
                 → 6 Ziffern mit führenden Nullen, angezeigt "123 456"
```
Vektoren: `pairing`.

### WebRTC
- Video: H.264 vom Mac, nur Empfang beim Client.
- Der Host legt zwei DataChannels an, beide geordnet und zuverlässig: **`control`** (jede Nachricht ein Binär-Frame mit JSON aus §4) und **`files`**.
- STUN-Standard: `stun:stun.l.google.com:19302`, `stun:stun.cloudflare.com:3478`.

### Kanal `files`
- Text-Frames: JSON `offer{id, name, size, purpose?}`, `complete{id, sha256}` (Hex, klein), `cancel{id}`. `purpose = "clipboard"`: Inhalt in die Zwischenablage statt speichern.
- Binär-Frames: 16 Bytes UUID (roh) ‖ Daten, Stücke zu 64 KiB, nacheinander pro Datei.
- Grenzen beim Empfang (D27): Datei 20 GB, Zwischenablage 50 MB, 4 gleichzeitig, 1 GB Platz frei lassen, nie mehr als angekündigt annehmen.

## 6. Internet: Relay über CloudKit (D13)

Container `iCloud.com.felixbaumann.macremote`, **öffentliche** Datenbank, Zugriff nur über Record-Namen (keine Abfragen). Schreiben braucht einen angemeldeten iCloud-Nutzer; jede Apple-ID genügt, sie muss nicht die des Macs sein. Nur der Ersteller darf einen Record ändern oder löschen; Sender löschen ihre Records nach 5 min.

```
sharedKey = HKDF(ikm = X25519(eigener privater, fremder öffentlicher Schlüssel),
                 salt = "macremote", info = "relay-v1", 32)
streamID(sender) = hex(HMAC-SHA256(sharedKey, "stream:" ‖ deviceID des Senders)[0..16])   (32 Zeichen, klein)
seal(klartext, recordName) = nonce(12, zufällig) ‖ ChaChaPoly(sharedKey, nonce, klartext, aad = recordName) ‖ tag
```

| Record (Typ) | Felder | Schreiber |
|---|---|---|
| `host-<MacID>` (`Host`) | `name` (immer `"Mac"`, D33), `deviceID`, `publicKey` (Bytes), `lastSeen` (Datum, jede Minute; online = jünger als 150 s), `nextPairRequest` (Zahl) | Mac |
| `pairreq-<MacID>-<n>` (`PairRequest`) | `clientKey` (Bytes), `box` = seal(JSON `{deviceID, deviceName, code}`) | Client |
| `m-<streamID>-<n>` (`Message`) | `box` = seal(JSON `{session, message, sent, hostName?}`) | Sender |
| `h-<streamID>` (`Head`) | `next` (Zahl): nächste Nummer, höchstens alle 30 s | Sender |

- Jede Richtung eines Gerätepaars ist ein Strom mit lückenlosen Nummern ab 0. Ist eine Nummer belegt, nimmt der Sender die nächste. Der Empfänger holt per Polling (aktiv jede Sekunde, sonst seltener) die nächsten Nummern plus `h-…`; fehlende Nummern überspringt er nach 10 s.
- `session` ist eine UUID pro Sitzung; `"pairing"` für Kopplungsantworten. `message` ist eine `SignalMessage` (§4), `sent` ein Datum (§4).
- `hostName` (optional, D33): der echte Mac-Name, nur in `pairReveal` und `accepted` der Session `"pairing"`, also erst nach geprüftem Code; nie in `denied`. Ältere Macs lassen ihn weg (dann gilt `name` aus `host-…`), ältere Clients ignorieren ihn.

### Koppeln über das Relay
1. Client liest `host-<MacID>`, berechnet `sharedKey` mit dessen `publicKey` und legt `pairreq-<MacID>-<nextPairRequest>` an (belegt → nächste Nummer).
2. Mac prüft den Code, wählt **danach** einen `hostNonce` und schickt im Strom an den Client (Session `"pairing"`) `pairReveal{hostNonce}`. Beide zeigen `comparisonCode(nonces = hostNonce)`.
3. Nach Bestätigung am Mac kommt `accepted`, sonst `denied`. Der Client speichert den Mac mit `presenceRecord = host-<MacID>` und dem Namen aus `hostName`.

Vektoren: `relay` (gemeinsamer Schlüssel, beide Strom-IDs, eine versiegelte Nachricht und eine Kopplungsanfrage mit festem Nonce).

### Windows: Zugriff über CloudKit Web Services (D28)
Ohne Apple-Framework per HTTPS (`api.apple-cloudkit.com`): `records/lookup` zum Lesen, `records/modify` zum Anlegen und Löschen. Dafür braucht es einen API-Token des Containers (CloudKit Console) und eine Anmeldung mit Apple-ID im Client, die einen `ckWebAuthToken` liefert. Genauer Ablauf: Aufgabe 25.

## 7. Authenticator-Code (TOTP, D13)
RFC 6238: HMAC-SHA1, 6 Ziffern, 30-s-Schritte, ±1 Schritt Toleranz, jeder Schritt nur einmal. Geheimnis 20 Bytes, im QR-Code als Base32 ohne Padding (`otpauth://totp/MacRemote:<Konto>?secret=…&issuer=MacRemote&algorithm=SHA1&digits=6&period=30`). Die Mac-App nimmt als Konto `<Mac-Name> (<MacID>)` (URL-kodiert), die Vektoren `<MacID>`. Der Client gibt den Code nur weiter, er prüft ihn nicht. Vektoren: `totp` (RFC-Geheimnis, auf 6 Ziffern gekürzt).

## 8. Testschlüssel der Vektoren
Private Schlüssel = `SHA256("macremote-vector:<Name>")` für `client-identity`, `client-ephemeral`, `host-identity`, `host-ephemeral`; Nonces ebenso (`host-nonce`, `client-nonce`, `relay-nonce-1/2`, letztere auf 12 Bytes gekürzt). Alle Byte-Folgen in der Datei sind Hex in Kleinbuchstaben.

## Host-Plattform und Tasten (D32)
- Der Host setzt `key`-Nachrichten 1:1 um. Auf einem Windows-Host gilt: `command` (55/54) = Win-Taste, `control` (59/62) = Strg, `option` (58/61) = Alt, `shift` = Umschalt. Tastencodes bleiben `MacKeyCode`; der Host rechnet sie in Scancodes um.
- Clients mit Apple-Tastatur (iPad, Mac) tauschen für einen Windows-Host ⌘ ↔ ⌃ (Code und Modifier-Bit), damit ⌘C dort kopiert. Der Windows-Client sendet für einen Windows-Host Strg als `control` und Win als `command`, also ohne Tausch.
