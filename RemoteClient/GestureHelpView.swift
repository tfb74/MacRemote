import SwiftUI

/// Explains the touch gestures; shown once at the first session and via the „?“ button.
struct GestureHelpView: View {
    @Environment(\.dismiss) private var dismiss

    static let seenKey = "gestureHelpSeen"

    var body: some View {
        NavigationStack {
            List {
                Section("Maus") {
                    row("hand.point.up.left", "Der Finger ist der Mauszeiger", "Wo du tippst, wird geklickt – zweimal schnell für Doppelklick")
                    row("hand.tap.fill", "Mit zwei Fingern tippen", "Rechtsklick")
                    row("hand.draw", "Mit einem Finger wischen", "Mauszeiger bewegen, ohne zu klicken")
                    row("hand.point.up.left.and.text", "Lange drücken und ziehen", "Ziehen, z. B. Fenster oder Text markieren")
                    row("arrow.up.and.down", "Mit zwei Fingern wischen", "Scrollen")
                }
                Section("Apple Pencil") {
                    row("pencil.tip", "Tippen / Strich ziehen", "Klick bzw. Ziehen mit gedrückter Maustaste – z. B. markieren oder zeichnen")
                    row("pencil.and.scribble", "Pencil über dem Display", "Bewegt den Zeiger (iPad Pro ab M2)")
                    row("hand.raised.slash", "Hand auflegen", "Wird ignoriert, solange der Pencil im Einsatz ist")
                    row("hand.tap", "Doppeltippen oder Drücken am Pencil", "Rechtsklick")
                }
                Section("Ansicht") {
                    row("arrow.up.left.and.arrow.down.right", "Zwei Finger auseinanderziehen", "Zoomen – die Ansicht folgt dem Zeiger bzw. dem Finger am Rand")
                    row("rectangle.and.hand.point.up.left", "Direkt oder Trackpad", "Direkt: der Finger ist der Zeiger (Standard). Trackpad: wie am MacBook, der Zeiger bewegt sich relativ.")
                    row("capsule", "Griffe oben und unten in der Mitte", "Antippen oder wegziehen: holt die Leisten über das Bild – der Rest des Displays gehört dem Mac.")
                }
                Section("Leisten") {
                    row("keyboard", "Tastatur", "Finger 2 Sekunden still in ein Textfeld halten, bis es vibriert – dann kommt sie von selbst. Sonst über die Leiste oben. Eine Hardware-Tastatur funktioniert direkt.")
                    row("command", "Sondertasten (Griff unten)", "esc, ⇥, ⌃, ⌥, ⇧, ⌘, Pfeile – Sondertasten gelten für die nächste Taste.")
                    row("doc.on.clipboard", "Einfügen", "Schickt deine Zwischenablage an den Mac. Am Mac Kopiertes landet automatisch auf dem iPad.")
                    row("doc.badge.arrow.up", "Datei senden", "Landet am Mac in Downloads › MacRemote.")
                    row("power", "Mac schläft?", "In der Liste antippen: Das iPad weckt ihn im selben WLAN auf. Am Mac „Wach halten“ (Einstellungen) macht ihn auch unterwegs erreichbar.")
                    row("leaf", "Bild (Blatt-Symbol)", "Automatisch spart Akku bei Stromsparmodus, Wärme, niedrigem Akku und mobilen Daten (15 fps, Auflösung des iPads). Oder fest: Beste Qualität / Energiesparen.")
                    row("gauge.with.dots.needle.33percent", "Verbindungsanzeige", "Antwortzeit, Bilder pro Sekunde, Datenrate, Weg (WLAN, Internet, Relay)")
                }
            }
            .navigationTitle("So bedienst du deinen Mac")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Los geht’s") {
                        UserDefaults.standard.set(true, forKey: Self.seenKey)
                        dismiss()
                    }
                }
            }
        }
    }

    private func row(_ icon: String, _ title: String, _ detail: String) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: icon).foregroundStyle(.tint)
        }
    }
}
