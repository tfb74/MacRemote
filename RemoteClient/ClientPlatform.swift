import Foundation
import UniformTypeIdentifiers
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// The few places where the iPad/iPhone client and the Mac client differ (M7, D32).
enum ClientPlatform {
    /// The name the host shows for this device.
    static var deviceName: String {
        #if canImport(UIKit)
        UIDevice.current.name
        #else
        Host.current().localizedName ?? "Mac"
        #endif
    }

    /// Received files. iPad: Files app › On My iPad › MacRemote › MacRemote (L6: fixed name).
    /// Mac: Downloads › MacRemote.
    static let receivedFolder: URL = {
        #if canImport(UIKit)
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("MacRemote")
        #else
        FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0].appendingPathComponent("MacRemote")
        #endif
    }()

    static func receivedInfo(fileName: String) -> String {
        #if canImport(UIKit)
        String(localized: "“\(fileName)” received – Files › MacRemote › MacRemote",
               comment: "Info after receiving a file; argument is the file name. The folder names are literal (Files app: app folder, then receive folder).")
        #else
        String(localized: "“\(fileName)” received – Downloads › MacRemote",
               comment: "Mac client: info after receiving a file; argument is the file name. Downloads is the Finder folder.")
        #endif
    }

    /// PNG data of an image, or nil if the data is no image.
    static func isImage(_ data: Data) -> Bool {
        #if canImport(UIKit)
        UIImage(data: data) != nil
        #else
        NSImage(data: data) != nil
        #endif
    }

    /// Loads an image from a paste/drop provider as PNG.
    static func loadPNG(from provider: NSItemProvider, completion: @escaping (Data) -> Void) -> Bool {
        #if canImport(UIKit)
        guard provider.canLoadObject(ofClass: UIImage.self) else { return false }
        provider.loadObject(ofClass: UIImage.self) { object, _ in
            if let png = (object as? UIImage)?.pngData() { completion(png) }
        }
        return true
        #else
        guard provider.canLoadObject(ofClass: NSImage.self) else { return false }
        provider.loadObject(ofClass: NSImage.self) { object, _ in
            if let png = (object as? NSImage).flatMap(pngData) { completion(png) }
        }
        return true
        #endif
    }

    #if !canImport(UIKit)
    static func pngData(_ image: NSImage) -> Data? {
        guard let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff) else { return nil }
        return bitmap.representation(using: .png, properties: [:])
    }
    #endif

    /// Content from the host stays on this device (no Handoff, iPad: expires) so it does not
    /// linger for other apps (D22).
    static func putOnPasteboard(png: Data? = nil, text: String? = nil) {
        #if canImport(UIKit)
        var item: [String: Any] = [:]
        if let png { item[UTType.png.identifier] = png }
        if let text { item[UTType.utf8PlainText.identifier] = text }
        UIPasteboard.general.setItems([item], options: [.localOnly: true,
                                                        .expirationDate: Date().addingTimeInterval(10 * 60)])
        #else
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        if let png { pasteboard.setData(png, forType: .png) }
        if let text { pasteboard.setString(text, forType: .string) }
        ownChangeCount = pasteboard.changeCount
        #endif
    }

    #if !canImport(UIKit)
    /// Pasteboard state after the last write from the host, so it is not sent back.
    nonisolated(unsafe) static var ownChangeCount = -1
    #endif
}
