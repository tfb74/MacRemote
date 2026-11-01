# Datenschutzerklärung

Stand: 1. November 2026 · Version 1

**Verantwortlich:** Felix Baumann, [ANSCHRIFT], [E-MAIL]

## Kurz gesagt
- Kein Konto, kein Tracking, keine Werbung, keine Analyse-Dienste.
- Der Anbieter betreibt keine eigenen Server. Bildschirm, Eingaben, Zwischenablage und Dateien gehen verschlüsselt direkt zwischen deinen Geräten.
- Für den Verbindungsaufbau über das Internet nutzen die Apps Apple iCloud. Dabei liegen der Name deines Macs und technische Kennungen in einer Datenbank, die der Anbieter einsehen kann (Abschnitt 3).

## 1. Daten auf deinen Geräten
Diese Daten bleiben auf deinen Geräten; der Anbieter hat keinen Zugriff:
- **Kopplungen:** Name, Geräte-ID und öffentlicher Schlüssel gekoppelter Geräte; der eigene private Schlüssel liegt im Schlüsselbund.
- **Sicherheitsprotokoll (Mac):** Sitzungen, Kopplungen und abgelehnte Versuche mit Zeitpunkt und Gerätename, höchstens 200 Einträge.
- **Empfangene Dateien** im Ordner „MacRemote“ und die **Einstellungen** der Apps.
- **Authenticator-Geheimnis (Mac)** im Schlüsselbund, falls du einen Authenticator einrichtest.

## 2. Während einer Sitzung
Bildschirminhalt, Maus- und Tastatureingaben, die Zwischenablage (wenn du sie synchronisierst) und Dateien, die du überträgst, gehen per WebRTC direkt zwischen iPad bzw. iPhone und Mac. Die Verbindung ist Ende-zu-Ende verschlüsselt (DTLS/SRTP). Der Anbieter kann diese Inhalte nicht sehen.

**Adresssuche (STUN):** Damit sich die Geräte auch über verschiedene Netze finden, fragen die Apps STUN-Server von Google (Google LLC, USA) und Cloudflare (Cloudflare, Inc., USA) nach der öffentlichen Adresse. Dabei erhalten diese Server die IP-Adresse und den Port deines Geräts, keine Inhalte.

**Relay (optional):** Wenn du am Mac ein eigenes Cloudflare-Konto als Relay einrichtest, laufen Verbindungen, die nicht direkt möglich sind, über Cloudflare. Die Inhalte bleiben verschlüsselt; Cloudflare sieht IP-Adressen, Zeitpunkte und Datenmengen. Das Vertragsverhältnis besteht dann zwischen dir und Cloudflare.

## 3. Verbindungsaufbau über iCloud
Für Verbindungen außerhalb des eigenen WLANs nutzen die Apps die öffentliche Datenbank der App in Apple iCloud (CloudKit). Dort werden gespeichert:
- **Ankündigung des Macs:** Name des Macs, MacRemote-ID, Geräte-ID, öffentlicher Schlüssel und Zeitpunkt der letzten Erreichbarkeit. Diese Angaben sind nicht verschlüsselt, damit ein iPad den Mac über seine ID finden kann. Sie bleiben gespeichert, solange MacRemote Host genutzt wird.
- **Kopplungsanfragen und Verbindungsnachrichten:** Ende-zu-Ende verschlüsselt; sie werden nach etwa fünf Minuten gelöscht.

Apple verarbeitet diese Daten als Dienstleister. Der Anbieter kann die öffentliche Datenbank technisch einsehen (Mac-Name, Kennungen, Zeitpunkte, nicht die verschlüsselten Inhalte) und tut das nur zur Fehlersuche oder bei Missbrauch. Tipp: Enthält der Name deines Macs deinen Namen, kannst du ihn in den Systemeinstellungen ändern.

Über den Apple Push Notification Service weckt iCloud die App, wenn eine neue Nachricht eintrifft; dabei verarbeitet Apple ein Geräte-Token.

## 4. Apple und App Store
Für Download, Updates und – wenn du es erlaubt hast – Absturzberichte gelten die Datenschutzbestimmungen von Apple. Absturzberichte erhält der Anbieter von Apple ohne deinen Namen.

## 5. Rechtsgrundlagen
- Art. 6 Abs. 1 lit. b DSGVO: Verarbeitung, die nötig ist, damit die Fernsteuerung funktioniert, wie du sie nutzt.
- Art. 6 Abs. 1 lit. f DSGVO: Adresssuche über STUN, Missbrauchsschutz und Fehlersuche; das berechtigte Interesse ist ein sicherer und funktionierender Verbindungsaufbau.

## 6. Übermittlung in Drittländer
Apple, Google und Cloudflare können Daten in den USA verarbeiten. Diese Unternehmen sind nach dem EU-US Data Privacy Framework zertifiziert; ergänzend gelten Standardvertragsklauseln der EU-Kommission.

## 7. Speicherdauer und Löschen
- Kopplungen und Protokoll löschst du in den Apps (Entkoppeln) oder durch Löschen der Apps.
- Verbindungsnachrichten in iCloud werden nach etwa fünf Minuten gelöscht.
- Die Ankündigung des Macs bleibt bis zur nächsten Aktualisierung bestehen. Wenn du MacRemote Host nicht mehr nutzt, löscht der Anbieter sie auf Anfrage per E-Mail.

## 8. Deine Rechte
Du hast das Recht auf Auskunft, Berichtigung, Löschung, Einschränkung der Verarbeitung, Datenübertragbarkeit und Widerspruch gegen Verarbeitungen nach Art. 6 Abs. 1 lit. f DSGVO. Wende dich dazu an die oben genannte E-Mail-Adresse. Du kannst dich außerdem bei einer Datenschutz-Aufsichtsbehörde beschweren.

## 9. Änderungen
Wenn sich die Apps ändern, kann sich auch diese Erklärung ändern. Die aktuelle Fassung findest du immer in beiden Apps.
