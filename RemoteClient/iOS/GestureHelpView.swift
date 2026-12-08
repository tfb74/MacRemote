import SwiftUI

/// Explains the touch gestures; shown once at the first session and via the „?“ button.
struct GestureHelpView: View {
    @Environment(\.dismiss) private var dismiss

    static let seenKey = "gestureHelpSeen"

    var body: some View {
        NavigationStack {
            List {
                Section("Mouse") {
                    row("hand.point.up.left", "Your finger is the mouse pointer", "Wherever you tap, it clicks – tap twice quickly to double-click")
                    row("hand.tap.fill", "Tap with two fingers", "Right-click")
                    row("hand.draw", "Swipe with one finger", "Move the pointer without clicking")
                    row("hand.point.up.left.and.text", "Press and hold, then drag", "Drag, e.g. move windows or select text")
                    row("arrow.up.and.down", "Swipe with two fingers", "Scroll")
                }
                Section("Apple Pencil") {
                    row("pencil.tip", "Tap / draw a stroke", "Click or drag with the mouse button held down – e.g. to select or draw")
                    row("pencil.and.scribble", "Pencil hovering over the display", "Moves the pointer (iPad Pro with M2 or later)")
                    row("hand.raised.slash", "Rest your hand", "Ignored while the Pencil is in use")
                    row("hand.tap", "Double-tap or squeeze the Pencil", "Right-click")
                }
                Section("View") {
                    row("arrow.up.left.and.arrow.down.right", "Spread two fingers apart", "Zoom – the view follows the pointer or the finger at the edge")
                    row("rectangle.and.hand.point.up.left", "Direct or trackpad", "Direct: your finger is the pointer (default). Trackpad: like on a MacBook, the pointer moves relatively.")
                    row("capsule", "Handles at the top and bottom center", "Tap or swipe: brings the bars over the picture – the rest of the display belongs to the Mac.")
                }
                Section("Bars") {
                    row("keyboard", "Keyboard", "Hold your finger still on a text field for 2 seconds until it vibrates – the keyboard then appears by itself. Otherwise use the bar at the top. A hardware keyboard works directly.")
                    row("command", "Special keys (handle at the bottom)", "esc, ⇥, ⌃, ⌥, ⇧, ⌘, arrows – modifier keys apply to the next key.")
                    row("doc.on.clipboard", "Paste", "Sends your clipboard to the Mac. Anything copied on the Mac lands on the iPad automatically.")
                    row("doc.badge.arrow.up", "Send file", "Lands on the Mac in Downloads › MacRemote.")
                    row("power", "Mac asleep?", "Tap it in the list: the iPad wakes it on the same Wi-Fi. “Keep awake” on the Mac (Settings) makes it reachable from anywhere.")
                    row("leaf", "Picture (leaf symbol)", "Automatic saves battery in Low Power Mode, when warm, on low battery and on mobile data (15 fps, iPad resolution). Or fixed: Best quality / Power saving.")
                    row("gauge.with.dots.needle.33percent", "Connection display", "Response time, frames per second, data rate, route (Wi-Fi, internet, relay)")
                }
            }
            .navigationTitle("How to control your Mac")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Got it") {
                        UserDefaults.standard.set(true, forKey: Self.seenKey)
                        dismiss()
                    }
                }
            }
        }
    }

    private func row(_ icon: String, _ title: LocalizedStringKey, _ detail: LocalizedStringKey) -> some View {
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
