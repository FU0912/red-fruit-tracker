import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct BackupDocumentPicker: UIViewControllerRepresentable {
    enum Mode {
        case restore
        case chooseFolder
        case saveBackup(URL)
    }

    var mode: Mode = .restore
    let onResult: (Result<URL, Error>) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onResult: onResult)
    }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker: UIDocumentPickerViewController
        switch mode {
        case .restore:
            picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: true)
        case .chooseFolder:
            picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder], asCopy: false)
        case .saveBackup(let file):
            // Moving returns a security-scoped URL for the saved document.
            picker = UIDocumentPickerViewController(forExporting: [file], asCopy: false)
        }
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
