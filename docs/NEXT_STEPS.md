# Nächste Schritte

Reihenfolge = Priorität. Oberster Punkt wird nach Abschluss von CURRENT_TASK dorthin verschoben.

## M1 – Abrundung
3a. Schärfe bei 5K/6K-Displays: bei Zoom nur den sichtbaren Ausschnitt streamen (`sourceRect`) – erst sinnvoll, wenn der Stream unter der nativen Auflösung liegt.
3c. Kontrollierter Test von Tastatur/Rechtsklick/Drag/Scrollen, z. B. gegen ein eigenes Test-Fenster auf dem Mac.


## M2 – Internet ohne eigenen Server
5. (M2-Code steht, siehe CURRENT_TASK – Tests nach PLA-Zustimmung.)
6. CloudKit-Schema für Production deployen (CloudKit Console), bevor TestFlight/App Store.
7. Sitzungs-Token im Schlüsselbund statt nur im Speicher? (heute: Neustart der iPad-App → Code erneut)

## M3 – Barrieren
9. TURN-Credentials (Cloudflare Realtime TURN) – kurzlebig; Ausgabe ohne eigenen Server klären (z. B. Cloudflare Worker oder CloudKit-Public-Record mit rotierendem Schlüssel → DECISIONS).
10. ICE-Policy: TURN über TCP/TLS 443 als Fallback; Tests: Mobilfunk, Hotspot, Full-Tunnel-VPN.

## M4 – Features
11. Clipboard-Sync für Bilder (Text ist fertig) – Bilder > 256 KiB brauchen den Datei-Kanal aus 12.
12. Dateiübertragung: Abbrechen-Knopf, mehrere parallele Anzeigen, Ordner (heute nur einzelne Dateien nacheinander).

## M5 – Produktreife
13. iOS-Onboarding (erste Schritte, Erklärung der Gesten); Mac-Einstellungsfenster bündeln.
14. Developer-ID-Signatur + Notarisierung (Mac), TestFlight (iOS).
15. Pairing fremder Macs (Public DB + Einmal-PIN), Monetarisierung.
