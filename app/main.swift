import SwiftUI
import AppKit

// MARK: - 模型

enum RowState { case pending, ok, warn, fail }

struct CheckRow: Identifiable {
    let id = UUID()
    let name: String
    let icon: String
    var state: RowState = .pending
    var detail: String = ""
}

enum Phase { case checking, ready, failed, switching, done, fixing }

final class VM: ObservableObject {
    @Published var rows: [CheckRow] = [
        CheckRow(name: "代理内核", icon: "cpu"),
        CheckRow(name: "TUN 网卡", icon: "cable.connector"),
        CheckRow(name: "出口 IP", icon: "globe.americas"),
        CheckRow(name: "IP 与上次一致", icon: "checkmark.seal"),
        CheckRow(name: "系统时区", icon: "clock"),
        CheckRow(name: "系统地区", icon: "flag"),
        CheckRow(name: "IPv6 外网检测", icon: "6.circle"),
        CheckRow(name: "DNS 走隧道", icon: "magnifyingglass"),
        CheckRow(name: "WebRTC", icon: "eye.slash"),
        CheckRow(name: "保镖在线", icon: "hand.raised"),
        CheckRow(name: "规则置顶", icon: "list.number"),
        CheckRow(name: "客户端语言", icon: "character.bubble"),
        CheckRow(name: "ASN 属性", icon: "network"),
        CheckRow(name: "服务连通性", icon: "antenna.radiowaves.left.and.right"),
    ]
    @Published var phase: Phase = .checking
    @Published var current = "?"
    @Published var hasB = false
    @Published var hasClaude = false
    @Published var hasAntigravity = false
    @Published var chatGPTURL: URL?
    @Published var lastCheck: Date?
    @Published var opening = ""
    @Published var launchError = ""
    var coreAvailable: Bool { FileManager.default.isReadableFile(atPath: core) }
    var chatPathOverride = ProcessInfo.processInfo.environment["CHATGPT_APP_PATH"]
    var openChat: (URL, @escaping (String?) -> Void) -> Void = { url, done in
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        config.createsNewApplicationInstance = false
        NSWorkspace.shared.openApplication(at: url, configuration: config) { app, error in
            DispatchQueue.main.async {
                done(error?.localizedDescription ?? (app == nil ? "系统没有返回应用实例" : nil))
            }
        }
    }
    static func chatGPTLocation(override: String?) -> URL? {
        let paths = override.map { [$0] } ?? ["/Applications/ChatGPT.app", NSHomeDirectory() + "/Applications/ChatGPT.app"]
        return paths.map { URL(fileURLWithPath: $0) }.first { url in
            guard url.pathExtension.lowercased() == "app",
                  let bundle = Foundation.Bundle(url: url),
                  let binary = bundle.executableURL else { return false }
            return FileManager.default.isExecutableFile(atPath: binary.path)
        }
    }
    @Published var banner = ""
    @Published var toast = ""
    @Published var note = ""

    let core = NSHomeDirectory() + "/.local/bin/claude-switch.sh"
    let claudeAppPath = ProcessInfo.processInfo.environment["CLAUDE_APP_PATH"] ?? "/Applications/Claude.app"
    let antigravityAppPath = ProcessInfo.processInfo.environment["ANTIGRAVITY_APP_PATH"] ?? "/Applications/Antigravity.app"
    private var toastClearWork: DispatchWorkItem?

    var canLaunch: Bool { phase == .ready }
    var isBusy: Bool { phase == .checking || phase == .fixing || phase == .switching }

    init() {
        detectInstalledApps()
    }

    func showToast(_ message: String, note: String = "", clearAfter seconds: TimeInterval? = 4.0) {
        toastClearWork?.cancel()
        toast = message
        self.note = note
        if let delay = seconds {
            let work = DispatchWorkItem { [weak self] in
                self?.toast = ""
                self?.note = ""
            }
            toastClearWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        }
    }

    func detectInstalledApps() {
        chatGPTURL = Self.chatGPTLocation(override: chatPathOverride)
        var isDir: ObjCBool = false
        hasClaude = FileManager.default.fileExists(atPath: claudeAppPath, isDirectory: &isDir) && isDir.boolValue
        isDir = false
        hasAntigravity = FileManager.default.fileExists(atPath: antigravityAppPath, isDirectory: &isDir) && isDir.boolValue
    }

    func run(_ args: [String], timeout: TimeInterval = 45, done: @escaping (String) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let started = Date()
            let tmp = "/tmp/switcher-out-\(UUID().uuidString).txt"
            FileManager.default.createFile(atPath: tmp, contents: nil)
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/bash")
            p.arguments = [self.core] + args
            if let fh = try? FileHandle(forWritingTo: URL(fileURLWithPath: tmp)) {
                p.standardOutput = fh
                p.standardError = fh
            }
            var timedOut = false
            let watchdog = DispatchWorkItem {
                if p.isRunning { timedOut = true; p.terminate() }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: watchdog)
            do { try p.run() } catch {
                watchdog.cancel()
                if let fh = p.standardOutput as? FileHandle { try? fh.close() }
                try? FileManager.default.removeItem(atPath: tmp)
                DispatchQueue.main.async { done("FAIL:无法启动脚本 \(error.localizedDescription)") }
                return
            }
            p.waitUntilExit()
            watchdog.cancel()
            if let fh = p.standardOutput as? FileHandle { try? fh.close() }
            let data = (try? Data(contentsOf: URL(fileURLWithPath: tmp))) ?? Data()
            let out = String(decoding: data, as: UTF8.self)  // 容错解码:坏字节替换而非整体失败
            try? FileManager.default.removeItem(atPath: tmp)
            let dbg = "[\(Date())] args=\(args) timedOut=\(timedOut) exit=\(p.terminationStatus) 耗时\(String(format: "%.1f", Date().timeIntervalSince(started)))s stdout=\(out.count)字符\n"
            if let h = try? FileHandle(forWritingTo: URL(fileURLWithPath: "/tmp/switcher-debug.log")) {
                h.seekToEndOfFile(); h.write(dbg.data(using: .utf8)!); h.closeFile()
            } else { try? dbg.write(toFile: "/tmp/switcher-debug.log", atomically: true, encoding: .utf8) }
            if timedOut {
                DispatchQueue.main.async { done("FAIL:操作超时，请重试") }
                return
            }
            DispatchQueue.main.async { done(out.trimmingCharacters(in: .whitespacesAndNewlines)) }
        }
    }

    func refresh() {
        launchError = ""
        lastCheck = nil
        toastClearWork?.cancel()
        phase = .checking
        banner = ""
        toast = ""
        note = ""
        detectInstalledApps()
        for i in rows.indices { rows[i].state = .pending; rows[i].detail = "" }
        guard coreAvailable else {
            phase = .failed
            banner = "未找到启动器核心。首次使用请先运行完整安装包内的「安装.command」。"
            return
        }
        run(["checkdetail"], timeout: 75) { out in
            self.applyChecks(out)
            let ready = self.banner.isEmpty && self.rows.allSatisfy { $0.state == .ok || $0.state == .warn }
            self.run(["status"]) { st in
                self.detectInstalledApps()
                self.current = st.contains("current=B") ? "B" : (st.contains("current=A") ? "A" : "未初始化")
                self.hasB = st.contains("hasB=1")
                self.lastCheck = Date()
                self.phase = ready ? .ready : .failed
            }
        }
    }

    // Only use the latest invocation. Count each row once even if the core repeats it.
    func applyChecks(_ output: String) {
        let keys = ["代理内核", "TUN网卡", "出口IP", "IP一致", "时区", "地区", "IPv6",
                    "DNS", "WebRTC", "保镖", "规则置顶", "客户端语言", "ASN属性", "生态可达性"]
        var seen = Set<Int>()
        for i in rows.indices { rows[i].state = .pending; rows[i].detail = "" }
        for line in output.split(separator: "\n") {
            let pair = line.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard pair.count == 2, let i = keys.firstIndex(of: String(pair[0])) else { continue }
            let bits = pair[1].split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            guard seen.insert(i).inserted else {
                rows[i].state = .fail
                rows[i].detail = "重复的检查结果，请重试"
                continue
            }
            rows[i].state = bits.first == "ok" ? .ok : (bits.first == "warn" ? .warn : .fail)
            rows[i].detail = bits.count > 1 ? String(bits[1]) : ""
        }
        if output.hasPrefix("FAIL:") { banner = String(output.dropFirst(5)) }
        else if seen.count < rows.count { banner = "仅收到 \(seen.count)/\(rows.count) 项结果，请重新检查。" }
        else { banner = "" }
    }

    func fixAll() {
        toastClearWork?.cancel()
        phase = .fixing
        toast = ""
        note = ""
        banner = "正在修复…（若弹出密码框请输入开机密码）"
        run(["fix"], timeout: 180) { out in
            let steps = out.split(separator: "\n").map(String.init).filter { $0.hasPrefix("FIX:") }.map { String($0.dropFirst(4)) }
            self.banner = steps.last ?? ""
            self.refresh()
        }
    }

    func switchTo(_ target: String) {
        guard canLaunch && hasClaude else { return }
        launchError = ""
        opening = "Claude"
        phase = .switching
        showToast("正在切换到账号 \(target)…", clearAfter: nil)
        run(["switch", target], timeout: 180) { out in
            if out.hasPrefix("FAIL:") {
                self.toastClearWork?.cancel()
                self.toast = ""
                self.phase = .failed
                self.banner = String(out.dropFirst(5))
                return
            }
            var extra = ""
            if target == "B" && !self.hasB { extra = "B 号首次使用：请在打开的 Claude 里登录 B 账号，登录一次即可。" }
            if out.hasPrefix("INFO:") { extra = "" }
            self.current = target
            self.phase = .ready
            let msg = out.hasPrefix("INFO:") ? "当前已是账号 \(target)，已打开 Claude" : "已切换到账号 \(target) 并启动 Claude"
            self.showToast(msg, note: extra, clearAfter: extra.isEmpty ? 4.0 : 8.0)
        }
    }


    func launchChatGPT() {
        guard canLaunch else { return }
        toast = ""
        detectInstalledApps()
        guard let url = chatGPTURL else { launchError = "没有找到 ChatGPT，请确认应用已安装。"; return }
        startOpening("ChatGPT")
        openChat(url) { [weak self] error in
            self?.finishOpening("ChatGPT", error: error)
        }
    }

    private func startOpening(_ name: String) {
        launchError = ""
        opening = name
        phase = .switching
        showToast("正在打开 \(name)…", clearAfter: nil)
    }

    private func finishOpening(_ name: String, error: String?) {
        phase = .ready
        if let error {
            toast = ""
            launchError = "无法打开 \(name) · \(error)"
        } else { showToast("已打开 \(name)") }
    }

    func launchAntigravity() {
        guard canLaunch && hasAntigravity else { return }
        startOpening("Antigravity")
        run(["launch-antigravity", "--skip-check"], timeout: 30) { out in
            if out.hasPrefix("FAIL:") {
                self.toastClearWork?.cancel()
                self.toast = ""
                self.phase = .failed
                self.banner = String(out.dropFirst(5))
                return
            }
            // 兼容老版核心脚本未包含 launch-antigravity 子命令时直接打开
            if out.contains("用法:") {
                let ok = NSWorkspace.shared.open(URL(fileURLWithPath: self.antigravityAppPath))
                if !ok {
                    self.toastClearWork?.cancel()
                    self.toast = ""
                    self.phase = .failed
                    self.banner = "无法启动 Antigravity"
                    return
                }
            }
            self.phase = .ready
            self.showToast("已启动 Antigravity", clearAfter: 4.0)
        }
    }
}

// MARK: - 界面

private let mint = Color(red: 0.36, green: 0.88, blue: 0.75)
private let gold = Color(red: 1, green: 0.76, blue: 0.38)
private let coral = Color(red: 1, green: 0.49, blue: 0.48)
private let ink = Color(red: 0.075, green: 0.09, blue: 0.125)
private let muted = Color.white.opacity(0.65)

struct ContentView: View {
    @StateObject private var vm: VM
    @State private var showNotice = false
    @State private var details: Bool
    let autoRefresh: Bool

    init(model: VM = VM(), autoRefresh: Bool = true, expanded: Bool = false) {
        _vm = StateObject(wrappedValue: model)
        _details = State(initialValue: expanded)
        self.autoRefresh = autoRefresh
    }

    private var failures: Int { vm.rows.filter { $0.state == .fail }.count }
    private var warnings: Int { vm.rows.filter { $0.state == .warn }.count }
    private var status: (String, Color, String) {
        switch vm.phase {
        case .checking: return ("正在检查环境", .cyan, "clock")
        case .failed: return (failures > 0 ? "\(failures) 项检查未通过" : "暂时无法启动", coral, "exclamationmark.circle.fill")
        case .fixing: return ("正在修复", gold, "wrench")
        case .switching: return ("正在打开 " + vm.opening, mint, "arrow.up.right")
        default:
            if warnings > 0 { return ("可以启动 · \(warnings) 项提醒", gold, "exclamationmark.triangle.fill") }
            return ("环境检查通过", mint, "checkmark.shield.fill")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Image(systemName: "shield.lefthalf.filled").font(.system(size: 23, weight: .medium))
                    .foregroundStyle(mint)
                Text("AI 安全启动器").font(.system(size: 19, weight: .semibold))
                Spacer()
                Button { vm.refresh() } label: { Image(systemName: "arrow.clockwise").frame(width: 24, height: 26) }
                    .disabled(vm.isBusy).help("重新检查环境").accessibilityLabel("重新检查环境")
                Button { showNotice = true } label: { Image(systemName: "info.circle").frame(width: 24, height: 26) }
                    .help("使用说明").accessibilityLabel("使用说明")
            }.font(.system(size: 15)).buttonStyle(.plain)

            VStack(spacing: 0) {
                launcherRow("Claude", path: vm.claudeAppPath, installed: vm.hasClaude,
                            subtitle: vm.current == "未初始化" ? "请选择账号" : (vm.current == "?" ? "选择账号" : "当前账号 " + vm.current)) {
                    ForEach(["A","B"], id: \.self) { target in
                        actionButton("账号 " + target, active: vm.hasClaude, primary: target == vm.current) {
                            vm.switchTo(target)
                        }.help(target == "B" && !vm.hasB ? "首次使用需登录" : "打开 Claude 账号 " + target)
                    }
                }
                Divider().padding(.leading, 74)
                launcherRow("ChatGPT", path: vm.chatGPTURL?.path, installed: vm.chatGPTURL != nil,
                            subtitle: "桌面应用") {
                    actionButton("打开", active: vm.chatGPTURL != nil, primary: true, arrow: true) { vm.launchChatGPT() }
                }
                Divider().padding(.leading, 74)
                launcherRow("Antigravity", path: vm.antigravityAppPath, installed: vm.hasAntigravity,
                            subtitle: "桌面应用") {
                    actionButton("打开", active: vm.hasAntigravity, primary: true, arrow: true) { vm.launchAntigravity() }
                }
            }
            .background(Color.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.white.opacity(0.09)))

            VStack(alignment: .leading, spacing: 10) {
                Button { details.toggle() } label: {
                    HStack(spacing: 8) {
                        if vm.isBusy {
                            ProgressView().controlSize(.small).frame(width: 17)
                        } else {
                            Image(systemName: status.2).foregroundStyle(status.1).font(.system(size: 16))
                        }
                        Text(status.0).font(.system(size: 13, weight: .semibold)).foregroundStyle(status.1)
                        Spacer()
                        if !vm.isBusy && vm.lastCheck != nil {
                            Text("\(vm.rows.filter { $0.state == .ok }.count)/\(vm.rows.count) 通过").monospacedDigit()
                        }
                        Text(details ? "收起" : "详情")
                        Image(systemName: details ? "chevron.up" : "chevron.down").font(.caption)
                    }.foregroundStyle(muted).font(.callout).contentShape(Rectangle())
                }.buttonStyle(.plain)
                if vm.phase == .failed || vm.phase == .fixing {
                    if !vm.banner.isEmpty {
                        Text(vm.banner).font(.callout).foregroundStyle(muted).lineLimit(3).help(vm.banner)
                    }
                    if vm.phase == .failed {
                        HStack {
                            Button("重新检查") { vm.refresh() }.keyboardShortcut("r", modifiers: .command)
                            if vm.coreAvailable && failures > 0 {
                                Button("一键修复") { vm.fixAll() }
                            }
                        }.controlSize(.regular)
                    }
                }
                if details {
                    Divider()
                    ScrollView {
                        VStack(spacing: 0) {
                            ForEach(orderedChecks) { row in
                                HStack(spacing: 9) {
                                    Image(systemName: row.icon).frame(width: 18).foregroundStyle(muted)
                                    Text(row.name).layoutPriority(1)
                                    Spacer(minLength: 4)
                                    Text(row.detail).font(.caption).foregroundStyle(muted).lineLimit(1).help(row.detail)
                                    stateIcon(row.state)
                                }.font(.callout).frame(height: 26)
                            }
                        }.padding(.trailing, 7)
                    }.frame(height: 180)
                }
            }
            .padding(14)
            .background(status.1.opacity(0.065), in: RoundedRectangle(cornerRadius: 13))
            .overlay(RoundedRectangle(cornerRadius: 13).stroke(status.1.opacity(0.16)))
            if !vm.launchError.isEmpty {
                Text(vm.launchError).foregroundStyle(coral).font(.callout).lineLimit(3).help(vm.launchError)
            } else if !vm.toast.isEmpty && vm.phase != .switching {
                Text([vm.toast, vm.note].filter { !$0.isEmpty }.joined(separator: "  ")).font(.callout)
                    .fixedSize(horizontal: false, vertical: true).foregroundStyle(mint)
            } else {
                HStack {
                    if let date = vm.lastCheck {
                        Text("上次检查").foregroundStyle(muted)
                        Text(date, style: .time).monospacedDigit()
                    } else { Text(vm.coreAvailable ? (vm.phase == .failed ? "本次检查未完成" : "正在获取最新检查结果") : "需要安装核心组件") }
                    Spacer()
                    Text("ChatGPT 不含后台守护").help("不切换 ChatGPT 账号，不包含后台进程守护。")
                }.font(.caption).foregroundStyle(muted)
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 22).padding(.bottom, 18).padding(.top, 16)
        .frame(width: 476)
        .fixedSize(horizontal: false, vertical: true)
        .background(LinearGradient(colors: [Color(red: 0.09, green: 0.16, blue: 0.19), ink, ink],
                                   startPoint: .topLeading, endPoint: .bottomTrailing).ignoresSafeArea())
        .preferredColorScheme(.dark)
        .onAppear { if autoRefresh { vm.refresh() } }
        .onChange(of: vm.phase) { phase in
            if phase == .failed && failures > 0 { details = true }
        }
        .sheet(isPresented: $showNotice) { NoticeView() }
    }

    private var orderedChecks: [CheckRow] {
        [RowState.fail, .warn, .pending, .ok].flatMap { state in vm.rows.filter { $0.state == state } }
    }

    func stateIcon(_ state: RowState) -> some View {
        Group {
            switch state {
            case .pending: Image(systemName: "minus.circle").foregroundStyle(muted).accessibilityLabel("无结果")
            case .ok: Image(systemName: "checkmark.circle.fill").foregroundStyle(mint).accessibilityLabel("通过")
            case .warn: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(gold).accessibilityLabel("提醒")
            case .fail: Image(systemName: "xmark.circle.fill").foregroundStyle(coral).accessibilityLabel("未通过")
            }
        }.frame(width: 16)
    }

    private func launcherRow<Actions: View>(_ name: String, path: String?, installed: Bool, subtitle: String,
                                           @ViewBuilder actions: () -> Actions) -> some View {
        HStack(spacing: 12) {
            if installed, let path {
                Image(nsImage: NSWorkspace.shared.icon(forFile: path)).resizable().frame(width: 42, height: 42)
            } else {
                Image(systemName: "app.dashed").font(.title).frame(width: 42, height: 42).foregroundStyle(muted)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(name).font(.system(size: 15, weight: .semibold))
                Text(installed ? subtitle : "未安装").font(.caption).foregroundStyle(muted)
            }
            Spacer(minLength: 2)
            HStack(spacing: 7) { actions() }
        }.padding(.horizontal, 16).frame(height: 76)
    }

    private func actionButton(_ label: String, active: Bool, primary: Bool, arrow: Bool = false,
                              action: @escaping () -> Void) -> some View {
        let enabled = active && vm.canLaunch
        return Button(action: action) {
            HStack(spacing: 5) {
                Text(label)
                if arrow { Image(systemName: "arrow.up.right").font(.caption.bold()) }
            }
            .font(.system(size: 13, weight: .semibold)).frame(width: arrow ? 83 : 66, height: 32)
            .foregroundStyle(!enabled ? Color.white.opacity(0.39) : (primary ? ink : Color.white))
            .background(primary && enabled ? mint : Color.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 9))
            .contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(!enabled)
    }
}

struct NoticeView: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("使用说明").font(.title2.bold())
            Text("启动前检查").font(.headline).foregroundStyle(mint)
            Text("展开检查栏可查看各项结果。黄色表示提醒，红色或结果不完整时无法启动。环境变化后，请点右上角刷新。")
            Text("应用与账号").font(.headline).foregroundStyle(mint)
            Text("Claude 保留两个账号入口。ChatGPT 和 Antigravity 使用各自的桌面应用，不在这里切换账号。应用安装后可刷新识别。")
            Text("保护范围").font(.headline).foregroundStyle(mint)
            Text("检查仅反映检测时的环境。原有后台守护针对 Claude 和 Antigravity，不包括 ChatGPT。启动器不会验证 ChatGPT 服务是否可用。")
            HStack { Spacer(); Button("完成") { dismiss() }.keyboardShortcut(.defaultAction) }
        }.padding(24).frame(width: 408).fixedSize(horizontal: false, vertical: true)
            .background(ink).preferredColorScheme(.dark)
    }
}

#if !LAUNCHER_TEST
// MARK: - App

class AppDelegate: NSObject, NSApplicationDelegate {
    // 关闭窗口即退出进程,杜绝"旧实例残留"
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@main
struct SwitcherApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        WindowGroup {
            ContentView()
                .background(WindowAccessor { win in
                    guard let w = win else { return }
                    w.titlebarAppearsTransparent = true
                    w.titleVisibility = .hidden
                    w.styleMask.insert(.fullSizeContentView)
                    w.isMovableByWindowBackground = true
                    w.standardWindowButton(.zoomButton)?.isEnabled = false
                })
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
    }
}

struct WindowAccessor: NSViewRepresentable {
    let cb: (NSWindow?) -> Void
    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        DispatchQueue.main.async { self.cb(v.window) }
        return v
    }
    func updateNSView(_ nsView: NSView, context: Context) {}
}
#endif
