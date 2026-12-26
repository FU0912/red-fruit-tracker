import Combine
import Darwin
import Foundation
import QuartzCore
import UIKit

struct PerformanceFrameMetrics {
    private(set) var callbacks = 0
    private(set) var elapsed: CFTimeInterval = 0
    private(set) var missedFrames = 0
    private(set) var longestInterval: CFTimeInterval = 0
    private(set) var slowIntervals = 0
    private(set) var stalls = 0

    var framesPerSecond: Double { elapsed > 0 ? Double(callbacks) / elapsed : 0 }

    mutating func add(interval: CFTimeInterval, expectedInterval: CFTimeInterval) {
        guard interval > 0, expectedInterval > 0 else { return }
        callbacks += 1
        elapsed += interval
        // Round to the nearest refresh slot so normal scheduling jitter does not count as a miss.
        missedFrames += max(0, Int((interval / expectedInterval).rounded()) - 1)
        longestInterval = max(longestInterval, interval)
        if interval >= 0.05 { slowIntervals += 1 }
        if interval >= 0.1 { stalls += 1 }
    }

    var summary: String {
        String(
            format: "%.1f FPS · 估算掉帧 %d · ≥50ms %d 次 · ≥100ms %d 次 · 最长 %.1fms · %d 样本",
            framesPerSecond, missedFrames, slowIntervals, stalls, longestInterval * 1000, callbacks
        )
    }
}

@MainActor
final class PerformanceDiagnostics: NSObject, ObservableObject {
    static let shared = PerformanceDiagnostics()
    static let library = "书架"
    static let statistics = "统计"
    static func detail(_ title: String) -> String { "作品详情｜\(title)" }

    @Published private(set) var isRecording = false
    @Published private(set) var eventCount = 0
    @Published private(set) var latestSample = "等待采样"
    @Published private(set) var totalSample = "等待采样"
    let recentEventLimit = 24

    var recentEvents: [String] { Array(lines.suffix(recentEventLimit).reversed()) }
    var hasLog: Bool { !lines.isEmpty }
    var currentPage: String { visiblePages.last?.name ?? selectedTab }
    var logText: String { lines.joined(separator: "\n") + "\n" }

    private struct Route {
        let label: String
        let source: String
        let destination: String?
        let start: CFTimeInterval
        let isTabSwitch: Bool
    }

    private struct ScrollTrace {
        let page: String
        let started: CFTimeInterval
        let startingOffset: CGFloat
        var release: CFTimeInterval?
        var peakVelocity: CGFloat = 0
        var lastOffset: CGFloat
        var measurements = PerformanceFrameMetrics()
    }

    private var lines: [String] = []
    private let logLimit = 10_000
    private var startTime: CFTimeInterval = 0
    private var selectedTab = PerformanceDiagnostics.library
    private var visiblePages: [(id: UUID, name: String)] = []
    private var isForeground = true
    private var isPanelVisible = false
    private var displayLink: CADisplayLink?
    private var lastTimestamp: CFTimeInterval?
    private var lastExpectedInterval: CFTimeInterval?
    private var window = PerformanceFrameMetrics()
    private var total = PerformanceFrameMetrics()
    private var windowPage = ""
    private var windowActivity = ""
    private var windowExpectedInterval: CFTimeInterval = 0
    private var windowStarted: CFTimeInterval = 0
    private var route: Route?
    private var routeReached: (route: Route, page: String)?
    private var nextFrameAction: (label: String, start: CFTimeInterval)?
    private var lastActions: [String: CFTimeInterval] = [:]
    private var scroll: ScrollTrace?
    private weak var scrollView: UIScrollView?

    func start() {
        guard !isRecording, lines.count < logLimit else { return }
        if lines.isEmpty {
            startTime = CACurrentMediaTime()
            append("性能诊断 v1 · \(Date.now.ISO8601Format())")
            let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
            let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
            var system = utsname()
            uname(&system)
            let device = withUnsafeBytes(of: &system.machine) { bytes in
                String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
            }
            append("设备 \(device) · iOS \(UIDevice.current.systemVersion) · App \(version) (\(build))")
            append("低电量模式：\(ProcessInfo.processInfo.isLowPowerModeEnabled ? "开启" : "关闭") · 热状态：\(ProcessInfo.processInfo.thermalState.rawValue)")
            append("FPS 为 CADisplayLink 回调频率。掉帧按系统回调间隔估算。切换耗时截至目标页面出现及其后的显示回调。快速滑动阈值 1200 pt/s。")
        }
        isRecording = true
        append("开始记录 · 当前页面：\(currentPage)")
        synchronizeSampler()
    }

    func stop() {
        guard isRecording else { return }
        stopSampler()
        append("停止记录 · 累计 \(total.summary)")
        isRecording = false
        publishSummary()
    }

    func clear() {
        guard !isRecording else { return }
        lines.removeAll()
        lastActions.removeAll()
        window = PerformanceFrameMetrics()
        total = PerformanceFrameMetrics()
        eventCount = 0
        latestSample = "等待采样"
        totalSample = "等待采样"
    }

    func setForeground(_ active: Bool) {
        guard isForeground != active else { return }
        isForeground = active
        if isRecording { append(active ? "应用回到前台" : "应用离开活动状态，暂停采样") }
        synchronizeSampler()
    }

    func setPanelVisible(_ visible: Bool) {
        guard isPanelVisible != visible else { return }
        isPanelVisible = visible
        synchronizeSampler()
        if isRecording { append(visible ? "打开诊断面板，暂停采样" : "关闭诊断面板，继续采样") }
        publishSummary()
    }

    func selectTab(_ page: String) {
        guard selectedTab != page else { return }
        requestPage("切换底部标签", destination: page, isTabSwitch: true)
        let previous = currentPage
        selectedTab = page
        // Tab roots may be cached by SwiftUI. Discard pages belonging to the previous tab.
        visiblePages.removeAll()
        changePage(from: previous, to: page, confirmAppearance: false)
    }

    func appeared(id: UUID, page: String) {
        let previous = currentPage
        visiblePages.removeAll { $0.id == id }
        visiblePages.append((id, page))
        changePage(from: previous, to: page)
    }

    func disappeared(id: UUID) {
        let previous = currentPage
        visiblePages.removeAll { $0.id == id }
        changePage(from: previous, to: currentPage)
    }

    func requestPage(_ label: String, destination: String? = nil, isTabSwitch: Bool = false) {
        guard displayLink != nil else { return }
        if label == "边缘滑动返回", route?.label == label { return }
        if let route { append("切换未完成 · \(route.label)") }
        route = Route(label: label, source: currentPage, destination: destination,
                      start: CACurrentMediaTime(), isTabSwitch: isTabSwitch)
        append("请求切换 · \(currentPage) · \(label)")
    }

    func cancelBackGesture() {
        guard route?.label == "边缘滑动返回" else { return }
        route = nil
        append("边缘滑动返回取消 · \(currentPage)")
    }

    func action(_ label: String, sampleNextFrame: Bool = false, minimumInterval: CFTimeInterval = 0) {
        guard isRecording else { return }
        if displayLink == nil, !isPanelVisible { return }
        let now = CACurrentMediaTime()
        if minimumInterval > 0 {
            let previous = lastActions[label] ?? -.infinity
            guard now - previous >= minimumInterval else { return }
            lastActions[label] = now
        }
        append("操作 · \(currentPage) · \(label)")
        if sampleNextFrame, displayLink != nil { nextFrameAction = (label, now) }
    }

    func workStarted() -> CFTimeInterval? {
        displayLink == nil ? nil : CACurrentMediaTime()
    }

    func workFinished(_ label: String, start: CFTimeInterval?) {
        guard displayLink != nil, let start else { return }
        let elapsed = (CACurrentMediaTime() - start) * 1000
        guard elapsed >= 8 else { return }
        append("主线程工作 · \(currentPage) · \(label) · \(ms(elapsed))")
    }

    func backgroundWorkFinished(_ label: String, duration: CFTimeInterval) {
        guard displayLink != nil else { return }
        append("后台计算 · \(label) · \(ms(duration * 1000))")
    }

    func scrollGesture(_ recognizer: UIPanGestureRecognizer, in view: UIScrollView, page: String) {
        guard displayLink != nil, page == currentPage else { return }
        let velocity = recognizer.velocity(in: view)
        switch recognizer.state {
        case .began, .changed:
            if scrollView !== view || scroll?.release != nil {
                guard abs(velocity.y) >= abs(velocity.x) else { return }
                finishScroll(reason: "开始新一段")
                scrollView = view
                let offset = view.contentOffset.y
                scroll = ScrollTrace(page: page, started: CACurrentMediaTime(), startingOffset: offset, lastOffset: offset)
                append("滚动开始 · \(page)")
            }
            if let trace = scroll, abs(velocity.y) > abs(trace.peakVelocity) {
                scroll?.peakVelocity = velocity.y
            }
        case .ended, .cancelled, .failed:
            guard scrollView === view, let trace = scroll, trace.release == nil else { return }
            if abs(velocity.y) > abs(trace.peakVelocity) { scroll?.peakVelocity = velocity.y }
            scroll?.release = CACurrentMediaTime()
            append("松手 · \(page) · \(scrollDescription(scroll ?? trace))")
        default:
            break
        }
    }

    private func changePage(from previous: String, to page: String, confirmAppearance: Bool = true) {
        guard displayLink != nil else { return }
        if previous != page {
            flushWindow()
            finishScroll(reason: "切换页面")
            append("页面切换 · \(previous) → \(page)")
        }
        if confirmAppearance, let route, route.source != page,
           route.destination == nil || route.destination == page {
            let elapsed = (CACurrentMediaTime() - route.start) * 1000
            append("目标页面出现 · \(route.label) → \(page) · \(ms(elapsed))")
            routeReached = (route, page)
            self.route = nil
        }
    }

    private func synchronizeSampler() {
        guard isRecording, isForeground, !isPanelVisible else {
            stopSampler()
            return
        }
        guard displayLink == nil else { return }
        windowStarted = CACurrentMediaTime()
        let link = CADisplayLink(target: self, selector: #selector(sampleFrame(_:)))
        displayLink = link
        link.add(to: .main, forMode: .common)
    }

    private func stopSampler() {
        guard let displayLink else { return }
        displayLink.invalidate()
        self.displayLink = nil
        flushWindow()
        finishScroll(reason: "采样暂停")
        if let route { append("切换采样未完成 · \(route.label)") }
        route = nil
        routeReached = nil
        nextFrameAction = nil
        lastTimestamp = nil
        lastExpectedInterval = nil
    }

    @objc private func sampleFrame(_ link: CADisplayLink) {
        if lines.count >= logLimit {
            append("已达到日志上限。请导出，然后清空日志以开始新测试。")
            stop()
            return
        }
        let now = CACurrentMediaTime()
        let expected = link.targetTimestamp - link.timestamp
        let page = currentPage
        if let previous = lastTimestamp, expected > 0 {
            let interval = link.timestamp - previous
            let baseline = max(expected, lastExpectedInterval ?? expected)
            let activity = activityLabel()
            if window.callbacks > 0, windowActivity != activity || windowPage != page { flushWindow() }
            if window.callbacks == 0 {
                windowPage = page
                windowActivity = activity
                windowExpectedInterval = baseline
            }
            window.add(interval: interval, expectedInterval: baseline)
            total.add(interval: interval, expectedInterval: baseline)
            if scroll != nil, let view = scrollView {
                scroll?.measurements.add(interval: interval, expectedInterval: baseline)
                scroll?.lastOffset = view.contentOffset.y
                if let release = scroll?.release, now - release > 0.07,
                   !view.isDragging, !view.isDecelerating {
                    finishScroll(reason: "停止")
                }
            } else if scroll != nil {
                finishScroll(reason: "离开滚动视图")
            }
        }
        lastTimestamp = link.timestamp
        lastExpectedInterval = expected > 0 ? expected : nil
        if let reached = routeReached {
            append("切换后显示回调 · \(reached.route.label) → \(reached.page) · \(ms((now - reached.route.start) * 1000))")
            routeReached = nil
        } else if let pending = route, pending.isTabSwitch, pending.destination == page {
            append("标签切换后显示回调（未观测到页面出现） · \(page) · \(ms((now - pending.start) * 1000))")
            route = nil
        }
        if let action = nextFrameAction {
            append("操作后显示回调 · \(page) · \(action.label) · \(ms((now - action.start) * 1000))")
            nextFrameAction = nil
        }
        if let route, now - route.start > 5 {
            append("5 秒内未确认目标页面 · \(route.label) · \(page)")
            self.route = nil
        }
        if now - windowStarted >= 1 { flushWindow() }
    }

    private func activityLabel() -> String {
        guard let scroll else { return "浏览/静止" }
        if scroll.release == nil { return "拖动" }
        return scrollView?.isDecelerating == true ? "惯性滚动" : "松手后"
    }

    private func finishScroll(reason: String) {
        guard let trace = scroll else { return }
        let duration = ms((CACurrentMediaTime() - trace.started) * 1000)
        let distance = String(format: "%.0f", trace.lastOffset - trace.startingOffset)
        append("滚动结束 · \(trace.page) · \(reason) · \(scrollDescription(trace)) · 内容偏移变化 \(distance) pt · \(duration) · \(trace.measurements.summary)")
        scroll = nil
        scrollView = nil
    }

    private func scrollDescription(_ trace: ScrollTrace) -> String {
        let velocity = trace.peakVelocity
        let direction = velocity < 0 ? "内容向下浏览" : velocity > 0 ? "内容向上浏览" : "方向未判定"
        let speed = abs(velocity) >= 1200 ? "快速" : "普通"
        return "\(direction) · \(speed) · 峰值 \(Int(abs(velocity))) pt/s"
    }

    private func flushWindow() {
        if window.callbacks > 0 {
            let refresh = String(format: "%.0f", 1 / windowExpectedInterval)
            let summary = "\(windowPage) · \(windowActivity) · \(window.summary) · 窗口起始参考 \(refresh) Hz"
            append("采样 · \(summary)")
            latestSample = summary
        }
        window = PerformanceFrameMetrics()
        windowStarted = CACurrentMediaTime()
        publishSummary()
    }

    private func publishSummary() {
        eventCount = lines.count
        if total.callbacks > 0 { totalSample = total.summary }
    }

    private func append(_ message: String) {
        let elapsed = CACurrentMediaTime() - startTime
        let timestamp = String(format: "%08.3f", max(0, elapsed))
        let singleLine = message.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\r", with: " ")
        lines.append("[+\(timestamp)s] \(singleLine)")
    }

    private func ms(_ value: Double) -> String { String(format: "%.1fms", value) }
}
