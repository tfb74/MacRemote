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
13. (Einstellungsfenster fertig.) Sprache: UI-Texte in Localizable.strings auslagern (Englisch für App Store).
14. Developer-ID-Signatur + Notarisierung (Mac), TestFlight (iOS).
15. Pairing fremder Macs (Public DB + Einmal-PIN), Monetarisierung.
