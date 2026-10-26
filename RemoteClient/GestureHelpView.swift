import SwiftUI

/// Explains the touch gestures; shown once at the first session and via the „?“ button.
struct GestureHelpView: View {
    @Environment(\.dismiss) private var dismiss

    static let seenKey = "gestureHelpSeen"

    var body: some View {
        NavigationStack {
            List {
                Section("Maus") {
                    row("hand.tap", "Tippen", "Klick – zweimal schnell für Doppelklick")
                    row("hand.tap.fill", "Mit zwei Fingern tippen", "Rechtsklick")
                    row("hand.draw", "Mit einem Finger wischen", "Mauszeiger bewegen")
                    row("hand.point.up.left.and.text", "Lange drücken und ziehen", "Ziehen, z. B. Fenster oder Text markieren")
                    row("arrow.up.and.down", "Mit zwei Fingern wischen", "Scrollen")
                }
                Section("Ansicht") {
                    row("arrow.up.left.and.arrow.down.right", "Zwei Finger auseinanderziehen", "Zoomen – die Ansicht folgt dem Zeiger bzw. dem Finger am Rand")
                    row("rectangle.and.hand.point.up.left", "Trackpad oder Direkt", "Trackpad: wie am MacBook, der Zeiger bewegt sich relativ. Direkt: der Finger ist der Zeiger.")
                }
                Section("Leiste oben") {
                    row("keyboard", "Tastatur", "Mit Sondertasten-Leiste (esc, ⌘, ⌥, ⌃, ⇧, Pfeile). Eine Hardware-Tastatur funktioniert direkt.")
                    row("doc.on.clipboard", "Einfügen", "Schickt deine Zwischenablage an den Mac. Am Mac Kopiertes landet automatisch auf dem iPad.")
                    row("doc.badge.arrow.up", "Datei senden", "Landet am Mac in Downloads › MacRemote.")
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
