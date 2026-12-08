import CoreImage.CIFilterBuiltins
import MacRemoteKit
import SwiftUI

/// QR code for authenticator apps plus the secret for manual entry (D13).
struct AuthenticatorSetupView: View {
    @ObservedObject var controller: HostController
    @State private var confirmsReset = false

    var body: some View {
        VStack(spacing: 16) {
            Text("Set Up Authenticator").font(.title2.bold())
            Text("Scan the code with your authenticator app (e.g. Apple Passwords, Google Authenticator, 1Password). On the iPad/iPhone you then enter the MacRemote ID and the current 6-digit code.")
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            if let image = qrImage(controller.authenticatorURI) {
                Image(nsImage: image)
                    .interpolation(.none)
                    .resizable()
                    .frame(width: 220, height: 220)
            }

            GroupBox {
                VStack(alignment: .leading, spacing: 6) {
                    LabeledContent("MacRemote ID", value: controller.macID)
                    LabeledContent("Secret (manual entry)", value: Base32.encode(controller.totp.secret))
                }
                .font(.body.monospaced())
                .textSelection(.enabled)
            }

            Button("Generate New Secret …", role: .destructive) { confirmsReset = true }
                .confirmationDialog("Generate new secret?", isPresented: $confirmsReset) {
                    Button("Generate", role: .destructive, action: controller.resetAuthenticator)
                } message: {
                    Text("Existing entries in authenticator apps will stop working. All paired devices will be unpaired and a running session ends – for the case that the code or secret fell into the wrong hands.")
                }
        }
        .padding(24)
        .frame(width: 420)
        .alert("Keychain Error", isPresented: Binding(get: { controller.authenticatorError != nil },
                                                      set: { if !$0 { controller.authenticatorError = nil } })) {
            Button("OK") {}
        } message: {
            Text(controller.authenticatorError ?? "")
        }
    }

    private func qrImage(_ string: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(string.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)),
              let cgImage = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: output.extent.width, height: output.extent.height))
    }
}
