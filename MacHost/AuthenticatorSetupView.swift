import CoreImage.CIFilterBuiltins
import MacRemoteKit
import SwiftUI

/// QR code for authenticator apps plus the secret for manual entry (D13).
struct AuthenticatorSetupView: View {
    @ObservedObject var controller: HostController
    @State private var confirmsReset = false

    var body: some View {
        VStack(spacing: 16) {
            Text("Authenticator einrichten").font(.title2.bold())
            Text("Scanne den Code mit deiner Authenticator-App (z. B. Apple Passwörter, Google Authenticator, 1Password). Auf dem iPad/iPhone gibst du dann die MacRemote-ID und den aktuellen 6-stelligen Code ein.")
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
                    LabeledContent("MacRemote-ID", value: controller.macID)
                    LabeledContent("Geheimnis (manuell)", value: Base32.encode(controller.totp.secret))
                }
                .font(.body.monospaced())
                .textSelection(.enabled)
            }

            Button("Neues Geheimnis erzeugen …", role: .destructive) { confirmsReset = true }
                .confirmationDialog("Neues Geheimnis erzeugen?", isPresented: $confirmsReset) {
                    Button("Erzeugen", role: .destructive, action: controller.resetAuthenticator)
                } message: {
                    Text("Bestehende Einträge in Authenticator-Apps funktionieren danach nicht mehr. Alle gekoppelten Geräte werden entkoppelt und eine laufende Sitzung endet – für den Fall, dass Code oder Geheimnis in falsche Hände geraten sind.")
                }
        }
        .padding(24)
        .frame(width: 420)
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
