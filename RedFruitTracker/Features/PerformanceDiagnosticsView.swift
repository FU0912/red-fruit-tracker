import SwiftUI
import UniformTypeIdentifiers
import UIKit

struct PerformanceDiagnosticsView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var diagnostics = PerformanceDiagnostics.shared
    @State private var exportDocument: PerformanceLogDocument?
    @State private var isExporting = false
    @State private var copyMessage = ""
    @State private var exportError: String?

    var body: some View {
        NavigationStack {
            List {
                Section("测试状态") {
                    LabeledContent("记录状态", value: diagnostics.isRecording ? "记录已开启" : "已停止")
                    LabeledContent("应用页面", value: diagnostics.currentPage)
                    LabeledContent("日志行数", value: "\(diagnostics.eventCount)")
                    Text("返回应用即可采样。重新打开这个窗口时会暂停采样，并显示刚才的结果。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                Section("性能数据") {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("最近一段").font(.subheadline.weight(.semibold))
                        Text(diagnostics.latestSample)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text("本次累计").font(.subheadline.weight(.semibold))
                        Text(diagnostics.totalSample)
                    }
                    Text("FPS 来自系统显示回调。日志含作品名、操作和设备版本，不记录评论内容、剪贴板内容或附件。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                Section {
                    if diagnostics.isRecording {
                        Button("返回并继续记录") { dismiss() }
                        Button("停止记录") { diagnostics.stop() }
                    } else {
                        Button("开始测试并返回") {
                            diagnostics.start()
                            if diagnostics.isRecording { dismiss() }
                        }
                        .accessibilityIdentifier("performance-start")
                    }
                    Button("复制日志") {
                        UIPasteboard.general.string = diagnostics.logText
                        copyMessage = "已复制日志"
                        diagnostics.action("从诊断面板复制日志")
                    }
                    .disabled(!diagnostics.hasLog)
                    .accessibilityIdentifier("performance-copy")
                    Button("导出日志到文件") {
                        diagnostics.action("准备导出日志文件")
                        exportDocument = PerformanceLogDocument(text: diagnostics.logText)
                        isExporting = true
                    }
                    .disabled(!diagnostics.hasLog)
                    .accessibilityIdentifier("performance-export")
                    Button("清空日志", role: .destructive) {
                        diagnostics.clear()
                        copyMessage = ""
                    }
                    .disabled(diagnostics.isRecording || !diagnostics.hasLog)
                    if !copyMessage.isEmpty { Text(copyMessage).foregroundStyle(.secondary) }
                }

                Section("最近日志") {
                    let events = diagnostics.recentEvents
                    if events.isEmpty {
                        Text("暂无记录").foregroundStyle(.secondary)
                    } else {
                        ForEach(events.indices, id: \.self) { index in
                            Text(events[index])
                                .font(.caption.monospaced())
                                .textSelection(.enabled)
                        }
                    }
                }
            }
            .navigationTitle("性能诊断")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .fileExporter(
                isPresented: $isExporting,
                document: exportDocument,
                contentType: .plainText,
                defaultFilename: "漫剧性能日志-\(Date.now.formatted(.iso8601.year().month().day().dateSeparator(.dash)))"
            ) { result in
                exportDocument = nil
                switch result {
                case .success(let url): diagnostics.action("日志导出完成 · \(url.lastPathComponent)")
                case .failure(let failure):
                    diagnostics.action("日志导出失败或取消 · \(failure.localizedDescription)")
                    exportError = failure.localizedDescription
                }
            }
            .alert("导出日志失败", isPresented: Binding(
                get: { exportError != nil },
                set: { if !$0 { exportError = nil } }
            )) {
                Button("好") { exportError = nil }
            } message: {
                Text(exportError ?? "")
            }
        }
        .onAppear { diagnostics.setPanelVisible(true) }
    }
}

private struct PerformanceLogDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.plainText]
    let text: String

    init(text: String) { self.text = text }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents,
              let text = String(data: data, encoding: .utf8) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        self.text = text
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }
}

extension View {
    func performancePage(_ name: String) -> some View {
        modifier(PerformancePageModifier(name: name))
    }
}

private struct PerformancePageModifier: ViewModifier {
    let name: String
    @State private var id = UUID()

    func body(content: Content) -> some View {
        content
            .onAppear { PerformanceDiagnostics.shared.appeared(id: id, page: name) }
            .onDisappear { PerformanceDiagnostics.shared.disappeared(id: id) }
    }
}

struct PerformanceScrollProbe: UIViewRepresentable {
    let page: String
    var findsList = false

    func makeCoordinator() -> Coordinator {
        Coordinator(page: page, findsList: findsList)
    }

    func makeUIView(context: Context) -> ProbeView {
        let probe = ProbeView()
        probe.isUserInteractionEnabled = false
        probe.isAccessibilityElement = false
        let coordinator = context.coordinator
        probe.onWindowChange = { [weak coordinator, weak probe] in
            guard let probe else { return }
            coordinator?.detach()
            if probe.window != nil { coordinator?.attach(from: probe) }
        }
        return probe
    }

    func updateUIView(_ view: ProbeView, context: Context) { context.coordinator.page = page }

    static func dismantleUIView(_ view: ProbeView, coordinator: Coordinator) {
        view.onWindowChange = nil
        coordinator.detach()
    }

    final class ProbeView: UIView {
        var onWindowChange: (() -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            onWindowChange?()
        }
    }

    @MainActor
    final class Coordinator: NSObject {
        var page: String
        private let findsList: Bool
        private weak var observed: UIScrollView?
        private var attachmentAttempt = 0

        init(page: String, findsList: Bool) {
            self.page = page
            self.findsList = findsList
        }

        func attach(from probe: UIView) {
            attachmentAttempt += 1
            findScrollView(for: probe, attachment: attachmentAttempt, retry: 0)
        }

        func detach() {
            attachmentAttempt += 1
            observed?.panGestureRecognizer.removeTarget(self, action: #selector(didPan(_:)))
            observed = nil
        }

        private func findScrollView(for probe: UIView, attachment: Int, retry: Int) {
            DispatchQueue.main.asyncAfter(deadline: .now() + (retry == 0 ? 0 : 0.05)) { [weak self, weak probe] in
                guard let self, attachment == self.attachmentAttempt,
                      let probe, probe.window != nil else { return }
                if let view = self.lookup(from: probe) {
                    self.observed = view
                    view.panGestureRecognizer.addTarget(self, action: #selector(self.didPan(_:)))
                } else if retry < 8 {
                    self.findScrollView(for: probe, attachment: attachment, retry: retry + 1)
                }
            }
        }

        private func lookup(from probe: UIView) -> UIScrollView? {
            var branch: UIView = probe
            for _ in 0..<10 {
                guard let parent = branch.superview else { break }
                if let scroll = parent as? UIScrollView,
                   !findsList || scroll is UICollectionView || scroll is UITableView {
                    return scroll
                }
                if findsList {
                    for sibling in parent.subviews where sibling !== branch {
                        if let list = findList(in: sibling, depth: 5) { return list }
                    }
                }
                branch = parent
            }
            return nil
        }

        private func findList(in view: UIView, depth: Int) -> UIScrollView? {
            if let view = view as? UICollectionView { return view }
            if let view = view as? UITableView { return view }
            guard depth > 0 else { return nil }
            for child in view.subviews {
                if let list = findList(in: child, depth: depth - 1) { return list }
            }
            return nil
        }

        @objc private func didPan(_ gesture: UIPanGestureRecognizer) {
            guard let observed else { return }
            PerformanceDiagnostics.shared.scrollGesture(gesture, in: observed, page: page)
        }
    }
}
