# Aktueller Task: M1 abschließen → M2 vorbereiten

**Ziel**: LAN-Prototyp ist fertig und robust. Nächster großer Schritt ist Verbindung über das Internet (M2), dafür wird ein kostenpflichtiger Apple-Developer-Account gebraucht.

## M1 – Stand (alles im iPad-Simulator verifiziert, sofern nicht anders vermerkt)
- [x] Live-Bild (2560×1662, 28–29 fps, ~0,9 Mbit/s, RTT 0–10 ms im LAN)
- [x] Maus per Trackpad-Geste, Cursor-Sync beim Verbinden und bei lokaler Mausbewegung (300,300 → 458,300 wie berechnet)
- [x] Pinch-Zoom ohne schwarzen Rand, Zurücksetzen-Knopf
- [x] Statistik-Overlay, Navigationstitel
- [x] „Immer erlauben“ (D8), feste Signierung (D9)
- [x] Auto-Reconnect: Host mitten in der Sitzung neu gestartet → Client nach ~2 s wieder verbunden
- [x] Logging (`MacRemoteKit.Log`, Subsystem `com.felixbaumann.macremote`)
- [ ] Tastatur (Soft-/Hardware), Rechtsklick, Drag, Scrollen, Display-Wechsel: gebaut, noch nicht verifiziert (Klicks/Tippen auf dem echten Mac bewusst vermieden)
- [ ] Ende-zu-Ende-Test mit echtem iPad/iPhone

## Offene Entscheidung für M2
- Ist Team `87G432SJNY` ein **kostenpflichtiger** Developer-Account? CloudKit (Signaling ohne eigenen Server) geht nur damit.

## Hinweise
- Logs: `/usr/bin/log show --last 5m --info --predicate 'subsystem == "com.felixbaumann.macremote"'` (`log` allein ist ein zsh-Builtin).
- Nach Erteilen der Bildschirmaufnahme startet macOS den Host neu – laufende Sitzungen brechen ab, der Client verbindet sich selbst wieder.
- Für Tests ohne Eingriff am Mac: Cursor lesen/setzen mit kleinen Swift-Skripten (`CGEvent(source: nil)?.location`, `CGWarpMouseCursorPosition`).
