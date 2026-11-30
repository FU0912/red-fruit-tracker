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
    @State private var selectedPath = "尚未选择文件夹"

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                Text("只验证文件夹选择器回调、目录访问授权和 Bookmark 保存，不会创建备份文件。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)

                Button {
                    log.record("打开文件夹选择器")
                    isShowingPicker = true
                } label: {
                    Label("选择文件夹", systemImage: "folder")
                        .frame(maxWidth: .infinity, minHeight: 48)
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("probe-open-folder-picker")

                VStack(alignment: .leading, spacing: 6) {
                    Text("选中的目录")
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
            .navigationTitle("文件夹回调探针")
        }
        .background {
            FolderPickerProbePresenter(isPresented: $isShowingPicker) { event in
                log.record(event.message)
                if let path = event.selectedPath {
                    selectedPath = path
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
    let selectedPath: String?
}

private struct FolderPickerProbePresenter: UIViewControllerRepresentable {
    @Binding var isPresented: Bool
    let onEvent: (PickerEvent) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIViewController(context: Context) -> UIViewController {
        let host = UIViewController()
        host.view.backgroundColor = .clear
        context.coordinator.update(isPresented: $isPresented, onEvent: onEvent)
        context.coordinator.record("稳定 Presenter host 创建 · Coordinator=\(context.coordinator.identifier)")
        return host
    }

    func updateUIViewController(_ host: UIViewController, context: Context) {
        let coordinator = context.coordinator
        coordinator.update(isPresented: $isPresented, onEvent: onEvent)
        guard isPresented, !coordinator.isPresenting else { return }

        DispatchQueue.main.async {
            guard self.isPresented, !coordinator.isPresenting else { return }
            guard host.viewIfLoaded?.window != nil else {
                coordinator.record("未呈现 Picker · Presenter 尚未进入窗口")
                return
            }

            let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder], asCopy: false)
            picker.allowsMultipleSelection = false
            picker.delegate = coordinator
            coordinator.retain(picker)
            let delegateIsCoordinator = picker.delegate === coordinator
            coordinator.record(
                "准备呈现文件夹 Picker · type=folder · asCopy=false · delegate=coordinator(\(delegateIsCoordinator)) · Coordinator=\(coordinator.identifier)"
            )
            coordinator.isPresenting = true
            host.present(picker, animated: true) {
                picker.presentationController?.delegate = coordinator
                coordinator.record("Picker 已呈现 · delegate=\(picker.delegate === coordinator)")
            }
        }
    }

    static func dismantleUIViewController(_ uiViewController: UIViewController, coordinator: Coordinator) {
        coordinator.record("稳定 Presenter host 销毁 · Coordinator=\(coordinator.identifier)")
    }

    @MainActor
    final class Coordinator: NSObject, UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate {
        let identifier = UUID().uuidString
        private var isPresented: Binding<Bool>?
        private var onEvent: ((PickerEvent) -> Void)?
        private var retainedPicker: UIDocumentPickerViewController?
        var isPresenting = false
        private var receivedDelegateCallback = false

        func update(isPresented: Binding<Bool>, onEvent: @escaping (PickerEvent) -> Void) {
            self.isPresented = isPresented
            self.onEvent = onEvent
        }

        func retain(_ picker: UIDocumentPickerViewController) {
            retainedPicker = picker
            record("Coordinator 持有 Picker 强引用")
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            receivedDelegateCallback = true
            record("Delegate didPickDocumentsAt 执行 · URL 数量=\(urls.count)")
            guard let url = urls.first else {
                send(PickerEvent(message: "回调执行，但没有返回 URL", selectedPath: nil))
                finishPicker()
                return
            }

            record("返回 URL · \(url.absoluteString) · path=\(url.path)")
            verifyAccessAndBookmark(for: url)
            finishPicker()
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            receivedDelegateCallback = true
            record("Delegate documentPickerWasCancelled 执行")
            send(PickerEvent(message: "用户取消选择", selectedPath: nil))
            finishPicker()
        }

        func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
            record(receivedDelegateCallback
                ? "Picker 已关闭 · Delegate 回调此前已执行"
                : "Picker 已关闭 · 没有收到 Delegate 回调")
            finishPicker()
        }

        private func finishPicker() {
            isPresenting = false
            retainedPicker = nil
            isPresented?.wrappedValue = false
        }

        private func send(_ event: PickerEvent) {
            onEvent?(event)
        }

        private func verifyAccessAndBookmark(for url: URL) {
            let hasAccess = url.startAccessingSecurityScopedResource()
            record("startAccessingSecurityScopedResource · \(hasAccess ? "成功" : "失败")")
            guard hasAccess else {
                send(PickerEvent(message: "回调已返回 URL，但目录授权未启动", selectedPath: url.path))
                return
            }
            defer { url.stopAccessingSecurityScopedResource() }

            do {
                let values = try url.resourceValues(forKeys: [.isDirectoryKey, .nameKey])
                record("目录读取成功 · isDirectory=\(values.isDirectory ?? false) · name=\(values.name ?? "未知")")
                guard values.isDirectory == true else {
                    send(PickerEvent(message: "回调返回的 URL 不是目录", selectedPath: url.path))
                    return
                }

                let bookmark = try url.bookmarkData(
                    options: .minimalBookmark,
                    includingResourceValuesForKeys: nil,
                    relativeTo: nil
                )
                UserDefaults.standard.set(bookmark, forKey: "folderPickerProbe.bookmark")
                guard let persistedBookmark = UserDefaults.standard.data(forKey: "folderPickerProbe.bookmark") else {
                    record("Bookmark 创建了，但从 UserDefaults 读回失败")
                    send(PickerEvent(message: "URL 已返回，Bookmark 保存失败", selectedPath: url.path))
                    return
                }
                record("Bookmark 已保存并读回 · 字节数=\(persistedBookmark.count)")

                var isStale = false
                let resolvedURL = try URL(
                    resolvingBookmarkData: persistedBookmark,
                    options: .withoutUI,
                    relativeTo: nil,
                    bookmarkDataIsStale: &isStale
                )
                record("Bookmark 解析 · stale=\(isStale) · path=\(resolvedURL.path)")
                let resolvedAccess = resolvedURL.startAccessingSecurityScopedResource()
                record("解析后的 Bookmark 授权 · \(resolvedAccess ? "成功" : "失败")")
                if resolvedAccess { resolvedURL.stopAccessingSecurityScopedResource() }

                let success = !isStale && resolvedAccess
                send(PickerEvent(
                    message: success ? "目录回调、授权和 Bookmark 验证成功" : "目录 URL 已返回，但 Bookmark 验证未通过",
                    selectedPath: resolvedURL.path
                ))
            } catch {
                record("目录访问或 Bookmark 验证失败 · \(error.localizedDescription)")
                send(PickerEvent(message: "目录 URL 已返回，但授权或 Bookmark 失败", selectedPath: url.path))
            }
        }

        func record(_ message: String) {
            send(PickerEvent(message: "[Coordinator \(identifier)] \(message)", selectedPath: nil))
        }

        deinit {
            print("[FolderPickerProbe] Coordinator 释放 · \(identifier)")
        }
    }
}
