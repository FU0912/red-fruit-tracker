import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct BackupDocumentPicker: UIViewControllerRepresentable {
    let onResult: (Result<URL, Error>) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onResult: onResult)
    }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: true)
        picker.delegate = context.coordinator
        picker.allowsMultipleSelection = false
        picker.shouldShowFileExtensions = true
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        private let onResult: (Result<URL, Error>) -> Void

        init(onResult: @escaping (Result<URL, Error>) -> Void) {
            self.onResult = onResult
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            guard let url = urls.first else {
                onResult(.failure(CocoaError(.fileNoSuchFile)))
                return
            }
            onResult(.success(url))
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            onResult(.failure(CocoaError(.userCancelled)))
        }
    }
}

@MainActor
final class BackupFolderBrowser: NSObject {
    private let window: UIWindow
    private weak var previousWindow: UIWindow?
    private let onSelection: (URL?) -> Void

    init?(over previousWindow: UIWindow, onSelection: @escaping (URL?) -> Void) {
        guard let scene = previousWindow.windowScene else { return nil }
        self.previousWindow = previousWindow
        self.onSelection = onSelection
        window = UIWindow(windowScene: scene)
        super.init()

        let browser = UIDocumentBrowserViewController(forOpening: [.folder])
        browser.allowsDocumentCreation = false
        browser.allowsPickingMultipleItems = true

        let finish = UIDocumentBrowserAction(
            identifier: "com.f.redfruittracker.confirm-backup-folder",
            localizedTitle: "完成",
            availability: [.navigationBar, .menu]
        ) { [weak self] urls in
            guard let folder = urls.first else { return }
            self?.finish(with: folder)
        }
        finish.supportsMultipleItems = false
        finish.supportedContentTypes = [UTType.folder.identifier]
        browser.customActions = [finish]
        browser.additionalLeadingNavigationBarButtonItems = [
            UIBarButtonItem(title: "取消", style: .plain, target: self, action: #selector(cancel))
        ]

        // The system document browser must be the root of its window.
        window.rootViewController = browser
        window.makeKeyAndVisible()
    }

    @objc private func cancel() {
        finish(with: nil)
    }

    private func finish(with folder: URL?) {
        onSelection(folder)
        window.isHidden = true
        previousWindow?.makeKey()
    }
}
