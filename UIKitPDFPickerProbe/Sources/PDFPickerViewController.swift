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

final class PDFPickerViewController: UIViewController, UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate {
    private let choosePDFButton = UIButton(type: .system)
    private let logView = UITextView()
    private var pendingResultAlert: UIAlertController?
    private var receivedPickerCallback = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground

        choosePDFButton.setTitle("选择 PDF 文件", for: .normal)
        choosePDFButton.titleLabel?.font = .systemFont(ofSize: 18, weight: .semibold)
        choosePDFButton.configuration = .filled()
        choosePDFButton.addTarget(self, action: #selector(selectPDF), for: .touchUpInside)
        choosePDFButton.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(choosePDFButton)

        logView.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        logView.textColor = .label
        logView.backgroundColor = .secondarySystemBackground
        logView.isEditable = false
        logView.isSelectable = true
        logView.alwaysBounceVertical = true
        logView.textContainerInset = UIEdgeInsets(top: 12, left: 10, bottom: 12, right: 10)
        logView.layer.cornerRadius = 12
        logView.clipsToBounds = true
        logView.accessibilityIdentifier = "pdf-picker-visible-log"
        logView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(logView)

        NSLayoutConstraint.activate([
            choosePDFButton.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            choosePDFButton.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 24),
            choosePDFButton.leadingAnchor.constraint(greaterThanOrEqualTo: view.layoutMarginsGuide.leadingAnchor),
            choosePDFButton.trailingAnchor.constraint(lessThanOrEqualTo: view.layoutMarginsGuide.trailingAnchor),
            choosePDFButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 52),
            logView.topAnchor.constraint(equalTo: choosePDFButton.bottomAnchor, constant: 18),
            logView.leadingAnchor.constraint(equalTo: view.layoutMarginsGuide.leadingAnchor),
            logView.trailingAnchor.constraint(equalTo: view.layoutMarginsGuide.trailingAnchor),
            logView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -16)
        ])

        record("应用启动，等待选择 PDF 文件")
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        presentPendingResultAlertIfPossible()
    }

    @objc private func selectPDF() {
        receivedPickerCallback = false
        record("用户点击「选择 PDF 文件」")

        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.pdf], asCopy: true)
        picker.delegate = self
        picker.allowsMultipleSelection = false

        record("创建 PDF Picker · type=pdf · asCopy=true · mode=\(picker.documentPickerMode) · allowsMultipleSelection=false · delegateIsSelf=\(picker.delegate === self) · picker=\(ObjectIdentifier(picker))")
        record("调用 present 呈现系统 PDF 选择器")
        present(picker, animated: true) { [weak self, weak picker] in
            guard let self, let picker else { return }
            picker.presentationController?.delegate = self
            record("PDF Picker 呈现完成 · picker=\(ObjectIdentifier(picker)) · delegateIsSelf=\(picker.delegate === self) · presentationDelegateIsSelf=\(picker.presentationController?.delegate === self)")
        }
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        receivedPickerCallback = true
        let selectedURL = urls.first
        record("【成功回调】didPickDocumentsAt · picker=\(ObjectIdentifier(controller)) · delegateIsSelf=\(controller.delegate === self)")
        record("URL 数量：\(urls.count)")
        for (index, url) in urls.enumerated() {
            record("URL[\(index)]：\(url.absoluteString)")
            record("路径[\(index)]：\(url.path)")
        }

        if let selectedURL {
            UIPasteboard.general.string = selectedURL.absoluteString
            record("首个 URL 已复制到剪贴板")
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
        receivedPickerCallback = true
        record("【取消回调】documentPickerWasCancelled · picker=\(ObjectIdentifier(controller)) · delegateIsSelf=\(controller.delegate === self)")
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

    func presentationControllerWillDismiss(_ presentationController: UIPresentationController) {
        record("系统选择器即将关闭 · didReceiveDelegateCallback=\(receivedPickerCallback)")
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        record("系统选择器已关闭 · didReceiveDelegateCallback=\(receivedPickerCallback)")
    }

    func presentationControllerDidAttemptToDismiss(_ presentationController: UIPresentationController) {
        record("系统选择器收到下滑关闭尝试 · didReceiveDelegateCallback=\(receivedPickerCallback)")
    }

    private func presentPendingResultAlertIfPossible() {
        guard let alert = pendingResultAlert, presentedViewController == nil else { return }
        pendingResultAlert = nil
        present(alert, animated: true)
    }

    private func record(_ message: String) {
        let timestamp = Date.now.formatted(date: .omitted, time: .standard)
        let line = "\(timestamp)  \(message)"
        print("[UIKitPDFPickerProbe] \(line)")
        let existingText = logView.text ?? ""
        let updatedText = existingText.isEmpty ? line : "\(existingText)\n\(line)"
        logView.text = updatedText
        logView.scrollRangeToVisible(NSRange(location: max(0, updatedText.utf16.count - 1), length: 1))
    }
}
