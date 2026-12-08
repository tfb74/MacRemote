import MacRemoteKit
import SwiftUI

/// Connecting, code entry, number comparison and end of a session; shared by the iPad/iPhone
/// session view and the Mac client (M7).
struct SessionStatusOverlay: View {
    @ObservedObject var controller: SessionController
    let onBack: () -> Void

    var body: some View {
        switch controller.status {
        case .connected:
            if controller.videoTrack == nil { ProgressView().tint(.white) }
        case .connecting:
            StatusCard(icon: "hourglass", text: Text("Connecting …"), showsProgress: true)
        case .waitingForApproval:
            StatusCard(icon: "lock.shield", text: Text("Please confirm the connection on the Mac."), showsProgress: true)
        case let .comparing(code):
            VStack(spacing: 12) {
                Image(systemName: "link.badge.plus").font(.largeTitle)
                Text(code).font(.system(size: 44, weight: .semibold, design: .monospaced))
                if controller.hasConfirmedComparison {
                    Text("Now confirm on the Mac that it shows the same number.").multilineTextAlignment(.center)
                    ProgressView()
                } else {
                    Text("Does the Mac show exactly the same number? Only then confirm.").multilineTextAlignment(.center)
                    HStack {
                        Button("Cancel", role: .cancel) { controller.confirmComparison(false) }
                            .buttonStyle(.bordered)
                        Button("Matches") { controller.confirmComparison(true) }
                            .buttonStyle(.borderedProminent)
                    }
                }
            }
            .padding(24)
            .frame(maxWidth: 320)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        case let .needsCode(message):
            CodeEntryCard(message: message, isPairing: controller.target.needsPairing,
                          onSubmit: controller.submit(code:), onSkip: controller.connectWithoutCode)
        case let .reconnecting(attempt):
            StatusCard(icon: "arrow.triangle.2.circlepath", text: Text("Connection interrupted – retrying (\(attempt)) …"), showsProgress: true)
        case let .ended(reason):
            VStack(spacing: 16) {
                StatusCard(icon: "xmark.circle", text: Text(verbatim: reason), showsProgress: false)
                Button("Back", action: onBack).buttonStyle(.borderedProminent)
            }
        }
    }
}

/// Asks for the authenticator code; iOS can fill it from the Passwords app.
struct CodeEntryCard: View {
    let message: String?
    let isPairing: Bool
    let onSubmit: (String) -> Void
    /// Offered when the Mac may not need a code („Code bei jeder Verbindung“ off there); never for pairing.
    let onSkip: () -> Void
    @State private var code = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "lock.rotation").font(.largeTitle)
            Text("Code from your authenticator app").font(.headline)
            if isPairing {
                Text("For pairing with this Mac. Afterwards you confirm the same number here and on the Mac.")
                    .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            if let message {
                Text(message).foregroundStyle(.red).multilineTextAlignment(.center)
            }
            TextField("000000", text: $code)
                #if os(iOS)
                .keyboardType(.numberPad)
                #endif
                .textContentType(.oneTimeCode)
                .font(.title.monospaced())
                .multilineTextAlignment(.center)
                .focused($focused)
                .onChange(of: code) { _, newValue in
                    if newValue.filter(\.isNumber).count == 6 { submit() }
                }
            Button("Connect", action: submit)
                .buttonStyle(.borderedProminent)
                .disabled(code.filter(\.isNumber).count != 6)
            if !isPairing {
                Button("Try without code", action: onSkip)
                    .font(.footnote)
            }
        }
        .padding(24)
        .frame(maxWidth: 320)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .onAppear { focused = true }
    }

    private func submit() {
        let digits = code.filter(\.isNumber)
        guard digits.count == 6 else { return }
        code = ""
        onSubmit(digits)
    }
}

struct StatusCard: View {
    let icon: String
    let text: Text
    let showsProgress: Bool

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: icon).font(.largeTitle)
            text.multilineTextAlignment(.center)
            if showsProgress { ProgressView() }
        }
        .padding(24)
        .frame(maxWidth: 320)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
    }
}

