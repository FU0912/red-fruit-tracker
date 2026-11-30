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
    private let copyLogButton = UIButton(type: .system)
    private let logView = UITextView()
    private var pendingResultAlert: UIAlertController?
    private var receivedPickerCallback = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground

        choosePDFButton.setTitle("选择文件夹", for: .normal)
        choosePDFButton.titleLabel?.font = .systemFont(ofSize: 18, weight: .semibold)
        choosePDFButton.configuration = .filled()
        choosePDFButton.addTarget(self, action: #selector(selectPDF), for: .touchUpInside)
        choosePDFButton.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(choosePDFButton)

        copyLogButton.setTitle("复制日志", for: .normal)
        copyLogButton.titleLabel?.font = .systemFont(ofSize: 15, weight: .semibold)
        copyLogButton.configuration = .bordered()
        copyLogButton.addTarget(self, action: #selector(copyLog), for: .touchUpInside)
        copyLogButton.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(copyLogButton)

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
            copyLogButton.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            copyLogButton.topAnchor.constraint(equalTo: choosePDFButton.bottomAnchor, constant: 6),
            copyLogButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 40),
            logView.topAnchor.constraint(equalTo: copyLogButton.bottomAnchor, constant: 8),
            logView.leadingAnchor.constraint(equalTo: view.layoutMarginsGuide.leadingAnchor),
            logView.trailingAnchor.constraint(equalTo: view.layoutMarginsGuide.trailingAnchor),
            logView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -16)
        ])

        record("应用启动，等待选择文件夹")
        record("实际运行 iOS 版本 · \(UIDevice.current.systemVersion)")
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        record("主界面显示")
        presentPendingResultAlertIfPossible()
    }

    @objc private func selectPDF() {
        receivedPickerCallback = false
        record("用户点击「选择文件夹」")

        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder], asCopy: false)
        record("Picker 实例已创建 · UIDocumentPickerViewController")

        picker.allowsMultipleSelection = false
        record("参数配置完成 · contentTypes=[folder] · asCopy=false · allowsMultipleSelection=false · mode=\(picker.documentPickerMode)")

        picker.delegate = self
        record("Delegate 已绑定 · delegateIsSelf=\(picker.delegate === self) · picker=\(ObjectIdentifier(picker))")

        record("开始 present 呈现系统文件夹选择器")
        present(picker, animated: true) { [weak self, weak picker] in
            guard let self, let picker else { return }
            picker.presentationController?.delegate = self
            record("present 完成 · picker=\(ObjectIdentifier(picker)) · delegateIsSelf=\(picker.delegate === self) · presentationDelegateIsSelf=\(picker.presentationController?.delegate === self)")
        }
    }

    @objc private func copyLog() {
        record("用户点击「复制日志」")
        record("正在复制当前完整诊断日志")
        UIPasteboard.general.string = logView.text ?? ""
        record("诊断日志已复制到剪贴板")
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        receivedPickerCallback = true
        let selectedURL = urls.first
        record("【成功回调】didPickDocumentsAt · picker=\(ObjectIdentifier(controller)) · delegateIsSelf=\(controller.delegate === self)")
        record("返回 URL 数量：\(urls.count)")
        for (index, url) in urls.enumerated() {
            record("URL[\(index)]：\(url.absoluteString)")
            record("路径[\(index)]：\(url.path)")
        }

        if let selectedURL {
            UIPasteboard.general.string = selectedURL.absoluteString
            record("首个 URL 已复制到剪贴板")
            pendingResultAlert = UIAlertController(
                title: "文件夹选择成功",
                message: "已收到文件夹 URL，并复制到剪贴板。\n\n\(selectedURL.absoluteString)",
                preferredStyle: .alert
            )
        } else {
            record("异常：成功回调执行，但 URL 数量为 0")
            pendingResultAlert = UIAlertController(
                title: "回调没有返回 URL",
                message: "didPickDocumentsAt 已触发，但 URL 数量为 0。",
                preferredStyle: .alert
            )
        }
        pendingResultAlert?.addAction(UIAlertAction(title: "好", style: .default) { [weak self] _ in
            self?.record("用户关闭结果提示")
        })
        DispatchQueue.main.async { [weak self] in
            self?.presentPendingResultAlertIfPossible()
        }
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        receivedPickerCallback = true
        record("【取消回调】documentPickerWasCancelled · picker=\(ObjectIdentifier(controller)) · delegateIsSelf=\(controller.delegate === self)")
        pendingResultAlert = UIAlertController(
            title: "系统返回取消",
            message: "收到 documentPickerWasCancelled，没有收到文件夹 URL。",
            preferredStyle: .alert
        )
        pendingResultAlert?.addAction(UIAlertAction(title: "好", style: .default) { [weak self] _ in
            self?.record("用户关闭取消提示")
        })
        DispatchQueue.main.async { [weak self] in
            self?.presentPendingResultAlertIfPossible()
        }
    }

    func presentationControllerWillDismiss(_ presentationController: UIPresentationController) {
        record("系统文件夹选择器即将关闭 · didReceiveDelegateCallback=\(receivedPickerCallback)")
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        record("系统文件夹选择器已关闭 · didReceiveDelegateCallback=\(receivedPickerCallback)")
    }

    func presentationControllerDidAttemptToDismiss(_ presentationController: UIPresentationController) {
        record("系统文件夹选择器收到下滑关闭尝试 · didReceiveDelegateCallback=\(receivedPickerCallback)")
    }

    private func presentPendingResultAlertIfPossible() {
        guard let alert = pendingResultAlert else { return }
        guard presentedViewController == nil else {
            record("结果提示暂缓显示 · 当前仍有界面正在呈现")
            return
        }
        pendingResultAlert = nil
        record("开始呈现结果提示 · title=\(alert.title ?? "")")
        present(alert, animated: true) { [weak self] in
            self?.record("结果提示呈现完成 · title=\(alert.title ?? "")")
        }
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
