import SwiftUI
import UniformTypeIdentifiers
import UIKit

@main
struct SwiftUIFolderImporterProbeApp: App {
    var body: some Scene {
        WindowGroup {
            FolderImporterProbeView()
        }
    }
}

private struct FolderImporterProbeView: View {
    @AppStorage("SwiftUIFolderImporterProbe.diagnosticLog") private var diagnosticLog = ""
    @State private var showImporter = false

    var body: some View {
        VStack(spacing: 12) {
            Button {
                record("用户点击「选择文件夹」")
                record("请求呈现 SwiftUI fileImporter · allowedContentTypes=[directory] · allowsMultipleSelection=false")
                showImporter = true
            } label: {
                Label("选择文件夹", systemImage: "folder")
                    .frame(maxWidth: .infinity, minHeight: 52)
            }
            .buttonStyle(.borderedProminent)

            Button {
                record("用户点击「复制日志」")
                UIPasteboard.general.string = diagnosticLog
            } label: {
                Label("复制日志", systemImage: "doc.on.doc")
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.bordered)

            ScrollViewReader { scrollProxy in
                ScrollView {
                    Text(diagnosticLog.isEmpty ? "等待操作日志。" : diagnosticLog)
                        .font(.system(size: 12, weight: .regular, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("swiftui-importer-visible-log")

                    Color.clear
                        .frame(height: 1)
                        .id("diagnostic-log-bottom")
                }
                .padding(12)
                .background(.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                .onChange(of: diagnosticLog) { _, _ in
                    scrollProxy.scrollTo("diagnostic-log-bottom", anchor: .bottom)
                }
            }
        }
        .padding(16)
        .navigationTitle("SwiftUI 文件夹探针")
        .fileImporter(
            isPresented: $showImporter,
            allowedContentTypes: [.directory],
            allowsMultipleSelection: false,
            onCompletion: handleImportResult,
            onCancellation: handleCancellation
        )
        .onChange(of: showImporter) { _, isPresented in
            record("SwiftUI fileImporter isPresented=\(isPresented)")
        }
        .onAppear {
            record("探针启动 · iOS \(UIDevice.current.systemVersion)")
            record("可视日志已加载 · 已累计 \(diagnosticLog.split(separator: "\n").count) 条")
        }
    }

    private func handleImportResult(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            record("【成功回调】fileImporter onCompletion")
            record("返回 URL 数量：\(urls.count)")
            for (index, url) in urls.enumerated() {
                record("URL[\(index)]：\(url.absoluteString)")
                record("路径[\(index)]：\(url.path)")
            }
            if urls.isEmpty {
                record("异常：成功结果中 URL 数量为 0")
            }
        case .failure(let error):
            let nsError = error as NSError
            record("【异常回调】fileImporter onCompletion failure")
            record("失败原因：\(error.localizedDescription)")
            record("NSError domain=\(nsError.domain) · code=\(nsError.code)")
        }
    }

    private func handleCancellation() {
        record("【取消回调】fileImporter onCancellation · 用户取消选择")
    }

    private func record(_ message: String) {
        let timestamp = Date.now.formatted(date: .omitted, time: .standard)
        let entry = "\(timestamp)  \(message)"
        diagnosticLog = diagnosticLog.isEmpty ? entry : "\(diagnosticLog)\n\(entry)"
        print("[SwiftUIFolderImporterProbe] \(entry)")
    }
}
