# Rechtstexte (Entwurf, D26)

Die Texte liegen im Kit, damit beide Apps dieselben zeigen:
`Packages/MacRemoteKit/Sources/MacRemoteKit/Resources/<de|en|es>.lproj/Terms.md` und `Privacy.md`.
Maßgeblich ist Deutsch; Englisch und Spanisch sind Übersetzungen.

**Status: Entwurf von Claude, nicht anwaltlich geprüft.** Vor dem Store-Start prüfen lassen.

## Vor der Veröffentlichung ausfüllen
- `[ANSCHRIFT]` / `[ADDRESS]` / `[DIRECCIÓN]` – ladungsfähige Anschrift (kein Postfach).
- `[E-MAIL]` / `[EMAIL]` / `[CORREO ELECTRÓNICO]` – Kontaktadresse für Support und Datenschutzanfragen.
- Bei Gründung einer UG/GmbH: Anbieter überall auf die Firma umstellen (inkl. Registergericht, Nummer, Vertretung).
- Impressum (`Impressum.md`) ebenso ausfüllen.

## Für die anwaltliche Prüfung
1. **Unentgeltlichkeit:** Gewährleistung (§ 524 BGB) und Haftung (§ 521 BGB) sind auf eine kostenlose Überlassung zugeschnitten. Bei Preis, Abo oder In-App-Kauf müssen Ziffer 6 und 7 umgestellt werden (Kardinalpflichten, vorhersehbarer Schaden).
2. **Wirksamkeit der Haftungsklausel** gegenüber Verbrauchern (§§ 307, 309 Nr. 7 BGB) und gegenüber Verbrauchern in anderen EU-Ländern.
3. **Apple-Mindestbedingungen** (Ziffer 12): Apple verlangt sie bei eigener EULA im App Store. Alternativ Apples Standard-EULA nutzen und diese Bedingungen zusätzlich in der App vereinbaren.
4. **Datenschutz:** Rolle von Apple bei der öffentlichen CloudKit-Datenbank (Auftragsverarbeiter?) und Nachweis des Drittlandtransfers (DPF, SCC) für Apple, Google (STUN) und Cloudflare (STUN; TURN im Konto des Nutzers).
5. **Open Source (D29):** Ziffer 3 verweist auf die MIT-Lizenz. Prüfen: Verhältnis zu Ziffer 12 (Apple-Mindestbedingungen, Apples Standard-EULA beschränkt Kopieren und Ändern) und ob der Hinweis zum Namen (README, Ziffer 3) ausreicht.
6. **Mac-Name** in der öffentlichen Datenbank: erledigt (D33, 2026-12-08). Der Record trägt nur noch den Platzhalter „Mac“, Abschnitt 3 der Datenschutzerklärung ist angepasst (Version 2). Ältere Mac-Versionen schreiben den Namen weiter, bis sie aktualisiert sind.
7. **Verbraucherschlichtung** (§ 36 VSBG): Hinweis ist nur nötig ab 10 Beschäftigten oder mit Website/AGB – Formulierung prüfen.

## Zustimmung in den Apps
- `LegalConsent.currentVersion` erhöhen, wenn sich ein Text inhaltlich ändert: Dann stimmen alle in beiden Apps erneut zu.
- Mac: Ohne Zustimmung lehnt der Host Verbindungen und Kopplungen ab („Mac nicht bereit“) und öffnet das Willkommensfenster.
- iPad: Zustimmung als Vollbild beim ersten Start; Texte jederzeit im Menü „Mehr“.

## Datenschutzerklärung im Netz
App Store Connect verlangt eine öffentliche URL. Die Texte müssen dafür noch als Webseite veröffentlicht werden (z. B. GitHub Pages) – zusammen mit dem Impressum.
