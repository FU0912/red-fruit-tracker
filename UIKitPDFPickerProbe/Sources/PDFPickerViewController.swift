import UIKit
import UniformTypeIdentifiers

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    var window: UIWindow?

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        let appWindow = UIWindow(frame: UIScreen.main.bounds)
        appWindow.rootViewController = PDFPickerViewController()
        window = appWindow
        appWindow.makeKeyAndVisible()
        return true
    }
}

final class PDFPickerViewController: UIViewController, UIDocumentPickerDelegate {
    private let choosePDFButton = UIButton(type: .system)
    private var pendingResultAlert: UIAlertController?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground

        choosePDFButton.setTitle("选择 PDF 文件", for: .normal)
        choosePDFButton.titleLabel?.font = .systemFont(ofSize: 18, weight: .semibold)
        choosePDFButton.configuration = .filled()
        choosePDFButton.addTarget(self, action: #selector(selectPDF), for: .touchUpInside)
        choosePDFButton.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(choosePDFButton)

        NSLayoutConstraint.activate([
            choosePDFButton.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            choosePDFButton.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            choosePDFButton.leadingAnchor.constraint(greaterThanOrEqualTo: view.layoutMarginsGuide.leadingAnchor),
            choosePDFButton.trailingAnchor.constraint(lessThanOrEqualTo: view.layoutMarginsGuide.trailingAnchor),
            choosePDFButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 52)
        ])
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        presentPendingResultAlertIfPossible()
    }

    @objc private func selectPDF() {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.pdf], asCopy: false)
        picker.delegate = self
        picker.allowsMultipleSelection = false

        record("创建 PDF Picker · type=pdf · asCopy=false · mode=\(picker.documentPickerMode == .open ? "open" : "other") · delegateIsSelf=\(picker.delegate === self)")
        present(picker, animated: true) { [weak self, weak picker] in
            guard let self, let picker else { return }
            record("PDF Picker 呈现完成 · delegateIsSelf=\(picker.delegate === self)")
        }
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        let selectedURL = urls.first
        record("【成功回调】didPickDocumentsAt · URL数量=\(urls.count)")
        record("【成功回调】URL=\(selectedURL?.absoluteString ?? "nil")")

        if let selectedURL {
            UIPasteboard.general.string = selectedURL.absoluteString
            pendingResultAlert = UIAlertController(
                title: "PDF 选择成功",
                message: "已收到文件 URL，并复制到剪贴板。\n\n\(selectedURL.absoluteString)",
                preferredStyle: .alert
            )
        } else {
            pendingResultAlert = UIAlertController(
                title: "回调没有返回 URL",
                message: "didPickDocumentsAt 已触发，但 URL 数量为 0。",
                preferredStyle: .alert
            )
        }
        pendingResultAlert?.addAction(UIAlertAction(title: "好", style: .default))
        DispatchQueue.main.async { [weak self] in
            self?.presentPendingResultAlertIfPossible()
        }
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        record("【取消回调】documentPickerWasCancelled · delegateIsSelf=\(controller.delegate === self)")
        pendingResultAlert = UIAlertController(
            title: "系统返回取消",
            message: "收到 documentPickerWasCancelled，没有收到文件 URL。",
            preferredStyle: .alert
        )
        pendingResultAlert?.addAction(UIAlertAction(title: "好", style: .default))
        DispatchQueue.main.async { [weak self] in
            self?.presentPendingResultAlertIfPossible()
        }
    }

    private func presentPendingResultAlertIfPossible() {
        guard let alert = pendingResultAlert, presentedViewController == nil else { return }
        pendingResultAlert = nil
        present(alert, animated: true)
    }

    private func record(_ message: String) {
        print("[UIKitPDFPickerProbe] \(message)")
    }
}
