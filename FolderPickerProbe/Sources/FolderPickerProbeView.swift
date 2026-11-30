import Combine
import SwiftUI
import UIKit

@MainActor
private final class ProbeLog: ObservableObject {
    @Published private(set) var entries: [String] = []

    func record(_ message: String) {
        let timestamp = Date.now.formatted(date: .omitted, time: .standard)
        let entry = "\(timestamp)  \(message)"
        entries.append(entry)
        print("[FolderPickerProbe] \(entry)")
    }

    var text: String { entries.joined(separator: "\n") }
}

struct FolderPickerProbeView: View {
    @StateObject private var log = ProbeLog()
    @State private var isShowingPicker = false
    @State private var selectedPath = "尚未收到文件 URL"

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                Text("临时测试 PDF 文件选择回调。进入 iCloud Drive，选择一个 PDF 文件，点右上角「打开」，等待 10 秒。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)

                Button {
                    log.record("开始 PDF 文件对照 · forOpeningContentTypes [.pdf], asCopy=false")
                    isShowingPicker = true
                } label: {
                    Label("选择 PDF 文件", systemImage: "doc.text")
                        .frame(maxWidth: .infinity, minHeight: 48)
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("probe-open-folder-picker")
                .disabled(isShowingPicker)

                VStack(alignment: .leading, spacing: 6) {
                    Text("系统返回的 PDF URL")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text(selectedPath)
                        .font(.footnote.monospaced())
                        .textSelection(.enabled)
                        .accessibilityIdentifier("probe-selected-path")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))

                HStack {
                    Text("诊断日志")
                        .font(.headline)
                    Spacer()
                    Button("复制日志") {
                        UIPasteboard.general.string = log.text
                        log.record("诊断日志已复制到剪贴板")
                    }
                    .accessibilityIdentifier("probe-copy-log")
                }

                ScrollView {
                    Text(log.text.isEmpty ? "等待选择目录。" : log.text)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("probe-event-log")
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
            }
            .padding(16)
            .navigationTitle("PDF 回调探针")
        }
        .background {
            FolderPickerProbePresenter(isPresented: $isShowingPicker) { event in
                log.record(event.message)
                if let selectedURL = event.selectedURL {
                    selectedPath = selectedURL.absoluteString
                }
            }
            .frame(width: 0, height: 0)
        }
        .task {
            log.record("探针就绪，等待打开目录选择器")
        }
    }
}

private struct PickerEvent {
    let message: String
    let selectedURL: URL?
}

private struct FolderPickerProbePresenter: UIViewControllerRepresentable {
    @Binding var isPresented: Bool
    let onEvent: (PickerEvent) -> Void

    func makeUIViewController(context: Context) -> FolderPickerHostController {
        let host = FolderPickerHostController()
        host.view.backgroundColor = .clear
        host.update(isPresented: $isPresented, onEvent: onEvent)
        host.record("长期存活的 UIKit Host 创建 · Host=\(host.identifier)")
        return host
    }

    func updateUIViewController(_ host: FolderPickerHostController, context: Context) {
        host.update(isPresented: $isPresented, onEvent: onEvent)
        guard isPresented else { return }
        host.presentFilePickerIfNeeded()
    }
}

@MainActor
private final class FolderPickerHostController: UIViewController, UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate {
    let identifier = UUID().uuidString

    private var setPresented: ((Bool) -> Void)?
    private var onEvent: ((PickerEvent) -> Void)?
    private var retainedPicker: UIDocumentPickerViewController?
    private var isPresentingPicker = false
    private var receivedDelegateCallback = false

    func update(
        isPresented: Binding<Bool>,
        onEvent: @escaping (PickerEvent) -> Void
    ) {
        setPresented = { isPresented.wrappedValue = $0 }
        self.onEvent = onEvent
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        record("UIKit Host 已进入窗口 · Host=\(identifier) · window=\(view.window != nil)")
    }

    func presentFilePickerIfNeeded() {
        guard !isPresentingPicker, retainedPicker == nil else { return }
        isPresentingPicker = true

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            guard viewIfLoaded?.window != nil else {
                isPresentingPicker = false
                record("未呈现 Picker · Host 尚未进入窗口 · Host=\(identifier)")
                return
            }

            let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.pdf], asCopy: false)
            picker.allowsMultipleSelection = false
            picker.delegate = self
            retainedPicker = picker
            receivedDelegateCallback = false

            record(
                "创建 PDF Picker · type=pdf · asCopy=false · documentPickerMode=\(picker.documentPickerMode == .open ? "open" : "other") · allowsMultipleSelection=false · Host=\(identifier) · Picker=\(ObjectIdentifier(picker)) · delegateIsHost=\(picker.delegate === self)"
            )

            present(picker, animated: true) { [weak self, weak picker] in
                guard let self, let picker else { return }
                picker.presentationController?.delegate = self
                record(
                    "Picker 呈现完成 · Host=\(identifier) · Picker=\(ObjectIdentifier(picker)) · pickerDelegateIsHost=\(picker.delegate === self) · presentationDelegateIsHost=\(picker.presentationController?.delegate === self)"
                )
            }
        }
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        receivedDelegateCallback = true
        record("【成功回调】didPickDocumentsAt · Host=\(identifier) · Picker=\(ObjectIdentifier(controller)) · delegateIsHost=\(controller.delegate === self)")
        record("URL数量：\(urls.count)")
        record("URL：\(urls.first?.absoluteString ?? "nil")")

        let selectedURL = urls.first
        send(PickerEvent(message: "【成功回调】已收到 \(urls.count) 个 URL", selectedURL: selectedURL))
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        receivedDelegateCallback = true
        record("【用户取消选择】documentPickerWasCancelled · Host=\(identifier) · Picker=\(ObjectIdentifier(controller)) · delegateIsHost=\(controller.delegate === self)")
        send(PickerEvent(message: "【用户取消选择】", selectedURL: nil))
    }

    func presentationControllerWillDismiss(_ presentationController: UIPresentationController) {
        recordDismissalState("presentationControllerWillDismiss", presentationController)
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        recordDismissalState("presentationControllerDidDismiss", presentationController)
        record(receivedDelegateCallback
            ? "Picker 已关闭 · 关闭前 Delegate 回调已执行 · Host=\(identifier)"
            : "Picker 已关闭 · 关闭前未收到 Delegate 回调 · Host=\(identifier)")
        retainedPicker = nil
        isPresentingPicker = false
        setPresented?(false)
    }

    func presentationControllerDidAttemptToDismiss(_ presentationController: UIPresentationController) {
        recordDismissalState("presentationControllerDidAttemptToDismiss", presentationController)
    }

    func presentationControllerShouldDismiss(_ presentationController: UIPresentationController) -> Bool {
        recordDismissalState("presentationControllerShouldDismiss -> true", presentationController)
        return true
    }

    private func recordDismissalState(_ event: String, _ presentationController: UIPresentationController) {
        let picker = retainedPicker
        record(
            "\(event) · Host=\(identifier) · Picker=\(picker.map { String(describing: ObjectIdentifier($0)) } ?? "nil") · pickerDelegateIsHost=\(picker?.delegate === self) · presentationDelegateIsHost=\(presentationController.delegate === self) · didReceiveDelegateCallback=\(receivedDelegateCallback)"
        )
    }

    func record(_ message: String) {
        send(PickerEvent(message: "[UIKit Host \(identifier)] \(message)", selectedURL: nil))
    }

    private func send(_ event: PickerEvent) {
        onEvent?(event)
    }
}
