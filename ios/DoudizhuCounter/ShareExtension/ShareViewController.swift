//
// ShareViewController.swift
// DoudizhuCounterShare Extension (Pending macOS/Xcode compilation & iPhone 15 verification)
// Receives user-shared screenshot from iOS system share sheet and writes into App Group inbox.
//
#if canImport(UIKit) && canImport(UniformTypeIdentifiers)
import UIKit
import UniformTypeIdentifiers

final class ShareViewController: UIViewController {
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        handleSharedItems()
    }

    private func handleSharedItems() {
        guard let items = extensionContext?.inputItems as? [NSExtensionItem] else {
            extensionContext?.completeRequest(returningItems: nil)
            return
        }
        let imageType = UTType.image.identifier
        for item in items {
            for provider in item.attachments ?? [] where provider.hasItemConformingToTypeIdentifier(imageType) {
                provider.loadItem(forTypeIdentifier: imageType, options: nil) { [weak self] dataOrURL, _ in
                    self?.saveImagePayload(dataOrURL)
                    DispatchQueue.main.async {
                        self?.extensionContext?.completeRequest(returningItems: nil)
                    }
                }
                return
            }
        }
        extensionContext?.completeRequest(returningItems: nil)
    }

    private func saveImagePayload(_ payload: NSSecureCoding?) {
        guard let container = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: "group.com.doudizhucounter.shared"
        ) else { return }
        let inbox = container.appendingPathComponent("ScreenshotInbox", isDirectory: true)
        try? FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        let dst = inbox.appendingPathComponent("share_\(Int(Date().timeIntervalSince1970)).png")
        if let url = payload as? URL, let data = try? Data(contentsOf: url) {
            try? data.write(to: dst, options: .atomic)
        } else if let image = payload as? UIImage, let data = image.pngData() {
            try? data.write(to: dst, options: .atomic)
        } else if let data = payload as? Data {
            try? data.write(to: dst, options: .atomic)
        }
    }
}
#endif
