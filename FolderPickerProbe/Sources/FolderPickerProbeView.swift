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
        .sheet(isPresented: $isShowingPicker, onDismiss: {
            log.record("SwiftUI 文件选择 sheet 已关闭")
        }) {
            FolderPickerProbePicker { event in
                log.record(event.message)
                if let path = event.selectedPath {
                    selectedPath = path
                    isShowingPicker = false
                }
            }
            .ignoresSafeArea()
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

private struct FolderPickerProbePicker: UIViewControllerRepresentable {
    let onEvent: (PickerEvent) -> Void

    func makeCoordinator() -> Coordinator {
        let coordinator = Coordinator(onEvent: onEvent)
        coordinator.record("Coordinator 创建 · \(coordinator.identifier)")
        return coordinator
    }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder], asCopy: false)
        picker.allowsMultipleSelection = false
        picker.delegate = context.coordinator
        context.coordinator.retain(picker)
        let delegateIsCoordinator = picker.delegate === context.coordinator
        context.coordinator.record(
            "文件夹选择器已创建 · type=folder · asCopy=false · delegate=coordinator(\(delegateIsCoordinator)) · coordinator=\(context.coordinator.identifier)"
        )
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    @MainActor
    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let identifier = UUID().uuidString
        private let onEvent: (PickerEvent) -> Void
        private var retainedPicker: UIDocumentPickerViewController?

        init(onEvent: @escaping (PickerEvent) -> Void) {
            self.onEvent = onEvent
        }

        func retain(_ picker: UIDocumentPickerViewController) {
            retainedPicker = picker
            record("Coordinator 持有 Picker 强引用")
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            record("Delegate didPickDocumentsAt 执行 · URL 数量=\(urls.count)")
            guard let url = urls.first else {
                onEvent(PickerEvent(message: "回调执行，但没有返回 URL", selectedPath: nil))
                return
            }

            record("返回 URL · \(url.absoluteString) · path=\(url.path)")
            verifyAccessAndBookmark(for: url)
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            record("Delegate documentPickerWasCancelled 执行")
            onEvent(PickerEvent(message: "用户取消选择", selectedPath: nil))
        }

        private func verifyAccessAndBookmark(for url: URL) {
            let hasAccess = url.startAccessingSecurityScopedResource()
            record("startAccessingSecurityScopedResource · \(hasAccess ? "成功" : "失败")")
            guard hasAccess else {
                onEvent(PickerEvent(message: "回调已返回 URL，但目录授权未启动", selectedPath: url.path))
                return
            }
            defer { url.stopAccessingSecurityScopedResource() }

            do {
                let values = try url.resourceValues(forKeys: [.isDirectoryKey, .nameKey])
                record("目录读取成功 · isDirectory=\(values.isDirectory ?? false) · name=\(values.name ?? "未知")")
                guard values.isDirectory == true else {
                    onEvent(PickerEvent(message: "回调返回的 URL 不是目录", selectedPath: url.path))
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
                    onEvent(PickerEvent(message: "URL 已返回，Bookmark 保存失败", selectedPath: url.path))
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
                onEvent(PickerEvent(
                    message: success ? "目录回调、授权和 Bookmark 验证成功" : "目录 URL 已返回，但 Bookmark 验证未通过",
                    selectedPath: resolvedURL.path
                ))
            } catch {
                record("目录访问或 Bookmark 验证失败 · \(error.localizedDescription)")
                onEvent(PickerEvent(message: "目录 URL 已返回，但授权或 Bookmark 失败", selectedPath: url.path))
            }
        }

        func record(_ message: String) {
            onEvent(PickerEvent(message: "[Coordinator \(identifier)] \(message)", selectedPath: nil))
        }

        deinit {
            print("[FolderPickerProbe] Coordinator 释放 · \(identifier)")
        }
    }
}
