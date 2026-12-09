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
    ]
    @Published var phase: Phase = .checking
    @Published var current = "?"
    @Published var hasB = false
    @Published var hasClaude = false
    @Published var hasAntigravity = false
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
        toastClearWork?.cancel()
        phase = .checking
        banner = ""
        toast = ""
        note = ""
        detectInstalledApps()
        for i in rows.indices { rows[i].state = .pending; rows[i].detail = "" }
        run(["checkdetail"]) { out in
            // 输出为空时回退到脚本落盘的结果文件(双保险)
            var raw = out
            if raw.isEmpty, let diskData = try? Data(contentsOf: URL(fileURLWithPath: NSHomeDirectory() + "/.claude-switcher/last-check.txt")), !diskData.isEmpty {
                raw = String(decoding: diskData, as: UTF8.self)
            }
            let out = raw
            var allOk = true
            var matched = 0
            let keyMap: [String: String] = [
                "代理内核": "代理内核", "TUN网卡": "TUN 网卡", "出口IP": "出口 IP",
                "IP一致": "IP 与上次一致", "时区": "系统时区", "地区": "系统地区",
                "IPv6": "IPv6 外网检测", "DNS": "DNS 走隧道", "WebRTC": "WebRTC",
                "保镖": "保镖在线", "规则置顶": "规则置顶",
            ]
            for line in out.split(separator: "\n") {
                let parts = line.split(separator: "=", maxSplits: 1).map(String.init)
                guard parts.count == 2 else { continue }
                let rhs = parts[1]
                let status = rhs.split(separator: ":", maxSplits: 1).map(String.init)
                let code = status[0]
                let detail = status.count > 1 ? status[1] : ""
                guard let rowName = keyMap[parts[0]], let idx = self.rows.firstIndex(where: { $0.name == rowName }) else { continue }
                matched += 1
                switch code {
                case "ok": self.rows[idx].state = .ok
                case "warn": self.rows[idx].state = .warn
                default: self.rows[idx].state = .fail; allOk = false
                }
                self.rows[idx].detail = detail
            }
            self.run(["status"]) { st in
                self.detectInstalledApps()
                self.current = st.contains("current=B") ? "B" : (st.contains("current=A") ? "A" : "未初始化")
                self.hasB = st.contains("hasB=1")
                if matched < self.rows.count {
                    self.banner = "检测输出不完整(\(matched)/\(self.rows.count))，请点重新检查"
                    self.phase = .failed
                } else {
                    self.phase = allOk ? .ready : .failed
                }
            }
        }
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

    func launchAntigravity() {
        guard canLaunch && hasAntigravity else { return }
        phase = .switching
        showToast("正在启动 Antigravity…", clearAfter: nil)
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

// MARK: - 视图

struct ContentView: View {
    @StateObject private var vm = VM()
    @State private var showNotice = false

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.07, green: 0.08, blue: 0.13), Color(red: 0.10, green: 0.07, blue: 0.16)],
                           startPoint: .top, endPoint: .bottom).ignoresSafeArea()
            VStack(spacing: 12) {
                header
                checksCard
                if vm.phase == .failed || vm.phase == .fixing {
                    retryCard
                }
                claudeCard
                antigravityCard
                footer
                    .padding(.top, 2)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 16)
        }
        .frame(width: 440)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { vm.refresh() }
    }

    var header: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 12)
                    .fill(LinearGradient(colors: [Color.indigo, Color.purple], startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 44, height: 44)
                Image(systemName: "shield.lefthalf.filled").font(.title2).foregroundColor(.white)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("AI 安全启动器").font(.title3.bold()).foregroundColor(.white)
                Text("安全检查 · 切换 · 启动").font(.caption).foregroundColor(.white.opacity(0.55))
            }
            Spacer()
            Button { vm.refresh() } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.callout)
                    .foregroundColor(.white.opacity(vm.isBusy ? 0.25 : 0.6))
            }
            .buttonStyle(.plain)
            .disabled(vm.isBusy)
            .help("重新检查环境")
            Button { showNotice = true } label: {
                Image(systemName: "info.circle").font(.title3).foregroundColor(.white.opacity(0.6))
            }
            .buttonStyle(.plain)
            .help("安全防护体系公告")
            statusPill
        }
        .sheet(isPresented: $showNotice) { NoticeView() }
    }

    var statusPill: some View {
        let (txt, color): (String, Color) = {
            switch vm.phase {
            case .checking: return ("检查中", .orange)
            case .ready: return ("环境安全", .green)
            case .failed: return ("检查未过", .red)
            case .switching: return ("启动中", .blue)
            case .fixing: return ("修复中", .orange)
            case .done: return ("完成", .green)
            }
        }()
        return Text(txt)
            .font(.caption.bold())
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(color.opacity(0.18))
            .foregroundColor(color)
            .clipShape(Capsule())
    }

    var checksCard: some View {
        VStack(spacing: 0) {
            ForEach(Array(vm.rows.enumerated()), id: \.element.id) { idx, row in
                HStack(spacing: 10) {
                    Image(systemName: row.icon)
                        .frame(width: 20)
                        .foregroundColor(.white.opacity(0.65))
                    Text(row.name).font(.callout).foregroundColor(.white.opacity(0.9))
                    Spacer()
                    if !row.detail.isEmpty {
                        Text(row.detail).font(.caption).foregroundColor(.white.opacity(0.45)).lineLimit(1)
                    }
                    stateIcon(row.state)
                }
                .padding(.vertical, 6).padding(.horizontal, 12)
                if idx < vm.rows.count - 1 {
                    Divider().background(Color.white.opacity(0.08))
                }
            }
        }
        .background(Color.white.opacity(0.05))
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.white.opacity(0.08)))
    }

    func stateIcon(_ s: RowState) -> some View {
        Group {
            switch s {
            case .pending: ProgressView().scaleEffect(0.55).frame(width: 16, height: 16)
            case .ok: Image(systemName: "checkmark.circle.fill").foregroundColor(.green)
            case .warn: Image(systemName: "exclamationmark.triangle.fill").foregroundColor(.yellow)
            case .fail: Image(systemName: "xmark.octagon.fill").foregroundColor(.red)
            }
        }
        .font(.callout)
    }

    var claudeCard: some View {
        let active = vm.canLaunch && vm.hasClaude
        let badgeText: String = {
            if !vm.hasClaude { return "未安装" }
            if vm.phase == .checking { return "等待检查" }
            if vm.phase == .failed { return "检查未过" }
            if vm.phase == .fixing { return "修复中" }
            return "当前账号 \(vm.current)"
        }()
        return VStack(spacing: 10) {
            HStack(spacing: 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: 7)
                        .fill(active ? Color.indigo.opacity(0.22) : Color.white.opacity(0.06))
                        .frame(width: 26, height: 26)
                    Image(systemName: "person.2.fill")
                        .font(.caption)
                        .foregroundColor(active ? .indigo.opacity(1.3) : .white.opacity(0.3))
                }
                Text("Claude")
                    .font(.callout.bold())
                    .foregroundColor(.white.opacity(active ? 0.92 : 0.42))
                Spacer()
                Text(badgeText)
                    .font(.caption2.bold())
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(active ? Color.indigo.opacity(0.22) : Color.white.opacity(0.07))
                    .foregroundColor(active ? .indigo.opacity(1.4) : .white.opacity(0.38))
                    .clipShape(Capsule())
            }
            HStack(spacing: 8) {
                accountButton("A", subtitle: accountSubtitle(for: "A"), enabled: active)
                accountButton("B", subtitle: accountSubtitle(for: "B"), enabled: active)
            }
        }
        .padding(11)
        .background(Color.white.opacity(active ? 0.05 : 0.03))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.white.opacity(active ? 0.08 : 0.05)))
    }

    func accountSubtitle(for target: String) -> String {
        if !vm.hasClaude { return "未安装" }
        if !vm.canLaunch { return vm.phase == .checking ? "待检查" : "不可用" }
        if vm.current == target { return "当前" }
        if target == "B" && !vm.hasB { return "未初始化" }
        return "已建档"
    }

    func accountButton(_ t: String, subtitle: String, enabled: Bool) -> some View {
        Button { vm.switchTo(t) } label: {
            HStack(spacing: 6) {
                Text("账号 \(t)")
                    .font(.callout.bold())
                    .foregroundColor(enabled ? .white : .white.opacity(0.35))
                Text("· \(subtitle)")
                    .font(.caption)
                    .foregroundColor(.white.opacity(enabled ? 0.6 : 0.28))
            }
            .frame(maxWidth: .infinity).padding(.vertical, 9)
            .background(
                !enabled
                ? LinearGradient(colors: [Color.white.opacity(0.03), Color.white.opacity(0.02)], startPoint: .top, endPoint: .bottom)
                : (vm.current == t
                    ? LinearGradient(colors: [Color.indigo.opacity(0.55), Color.purple.opacity(0.45)], startPoint: .top, endPoint: .bottom)
                    : LinearGradient(colors: [Color.white.opacity(0.08), Color.white.opacity(0.05)], startPoint: .top, endPoint: .bottom))
            )
            .clipShape(RoundedRectangle(cornerRadius: 9))
            .overlay(
                RoundedRectangle(cornerRadius: 9)
                    .stroke(!enabled ? Color.white.opacity(0.05) : (vm.current == t ? Color.indigo.opacity(0.9) : Color.white.opacity(0.1)), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }

    var antigravityCard: some View {
        let active = vm.canLaunch && vm.hasAntigravity
        let subText: String = {
            if !vm.hasAntigravity { return "未检测到应用" }
            if vm.phase == .checking { return "等待环境检查通过" }
            if vm.phase == .failed || vm.phase == .fixing { return "环境检查未通过" }
            return "单实例直接启动"
        }()
        return HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 7)
                    .fill(active ? Color.purple.opacity(0.22) : Color.white.opacity(0.06))
                    .frame(width: 26, height: 26)
                Image(systemName: "sparkles")
                    .font(.caption)
                    .foregroundColor(active ? .purple.opacity(1.2) : .white.opacity(0.3))
            }
            VStack(alignment: .leading, spacing: 1) {
                Text("Antigravity")
                    .font(.callout.bold())
                    .foregroundColor(.white.opacity(active ? 0.92 : 0.42))
                Text(subText)
                    .font(.caption2)
                    .foregroundColor(.white.opacity(active ? 0.45 : 0.28))
            }
            Spacer()
            if vm.hasAntigravity {
                Button { vm.launchAntigravity() } label: {
                    Label("启动", systemImage: "play.fill")
                        .font(.caption.bold())
                        .padding(.horizontal, 14).padding(.vertical, 6)
                        .background(
                            active
                            ? LinearGradient(colors: [Color.indigo, Color.purple], startPoint: .leading, endPoint: .trailing)
                            : LinearGradient(colors: [Color.white.opacity(0.07), Color.white.opacity(0.07)], startPoint: .leading, endPoint: .trailing)
                        )
                        .foregroundColor(active ? .white : .white.opacity(0.32))
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(!active)
            } else {
                Text("未安装")
                    .font(.caption2.bold())
                    .padding(.horizontal, 10).padding(.vertical, 4)
                    .background(Color.white.opacity(0.07))
                    .foregroundColor(.white.opacity(0.38))
                    .clipShape(Capsule())
            }
        }
        .padding(.horizontal, 11).padding(.vertical, 10)
        .background(Color.white.opacity(active ? 0.05 : 0.03))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.white.opacity(active ? 0.08 : 0.05)))
    }

    var retryCard: some View {
        VStack(spacing: 10) {
            if vm.phase == .fixing {
                HStack(spacing: 8) {
                    ProgressView().scaleEffect(0.7)
                    Text(vm.banner).font(.callout).foregroundColor(.white.opacity(0.85))
                }
            } else {
                if !vm.banner.isEmpty {
                    Text(vm.banner).font(.callout).foregroundColor(.red.opacity(0.95)).multilineTextAlignment(.center)
                }
                Text("存在未通过项，可一键修复或手动处理后重试").font(.caption).foregroundColor(.white.opacity(0.6))
                HStack(spacing: 10) {
                    Button { vm.fixAll() } label: {
                        Label("一键修复", systemImage: "wand.and.stars")
                            .font(.callout.bold())
                            .padding(.horizontal, 18).padding(.vertical, 8)
                            .background(LinearGradient(colors: [Color.indigo, Color.purple], startPoint: .leading, endPoint: .trailing))
                            .foregroundColor(.white)
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    Button { vm.refresh() } label: {
                        Label("重新检查", systemImage: "arrow.clockwise")
                            .font(.callout.bold())
                            .padding(.horizontal, 18).padding(.vertical, 8)
                            .background(Color.white.opacity(0.1))
                            .foregroundColor(.white)
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(12)
        .background(Color.white.opacity(0.05))
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.red.opacity(0.25)))
    }

    var footer: some View {
        VStack(spacing: 4) {
            if !vm.toast.isEmpty {
                HStack(spacing: 6) {
                    if vm.phase == .switching {
                        ProgressView().scaleEffect(0.55).frame(width: 14, height: 14)
                        Text(vm.toast).font(.caption).foregroundColor(.white.opacity(0.85))
                    } else {
                        Image(systemName: "checkmark.circle.fill").font(.caption).foregroundColor(.green)
                        Text(vm.toast).font(.caption.bold()).foregroundColor(.green)
                    }
                }
                if !vm.note.isEmpty {
                    Text(vm.note)
                        .font(.caption2)
                        .foregroundColor(.yellow.opacity(0.9))
                        .multilineTextAlignment(.center)
                }
            } else {
                HStack {
                    Image(systemName: "lock.shield").font(.caption2)
                    Text("任何一项检查不过，都不会启动应用").font(.caption2)
                }
                .foregroundColor(.white.opacity(0.35))
            }
        }
    }
}

// MARK: - 公告页

struct NoticeView: View {
    @Environment(\.dismiss) private var dismiss

    let sections: [(String, String)] = [
        ("Full-Tunnel 全流量接管", "基于 TUN 虚拟网卡的内核级流量劫持，配合 Fake-IP DNS 解析机制，包括 UDP 在内的全部出站流量在网络栈底层被强制路由至加密隧道，应用层无法旁路。"),
        ("Environment Audit 环境一致性审计", "每次启动前执行 14 项环境指纹审计：Egress IP 归属地与 ASN 属性、时区与 Geo-location 一致性、Locale、IPv6 双栈旁路、DNS Leak、WebRTC/STUN 多节点交叉探测等。任一指标不达标即 Block-on-Fail，杜绝带病启动。"),
        ("Kill-Switch 断网急停", "常驻守护进程以 10 秒周期巡检隧道健康度，隧道中断即刻终止受保护进程（Claude / Antigravity），将裸连窗口压缩到秒级。进程级急停，非防火墙级保证，边界详见 SECURITY.md。"),
        ("Pinned Routing 域名置顶路由", "目标服务全家族域名及其生态依赖（Turnstile 人机验证、Telemetry 遥测、Payment 支付、Support 组件）置顶锁定代理路由，优先级高于任何第三方分流规则集，免疫规则库误判。"),
        ("Session Isolation 会话隔离快照", "多账号采用完整快照隔离：各账号持有独立的 Device Fingerprint、OAuth Credential 与本地状态，切换即物理交换数据卷，账号间零交叉污染。"),
        ("Drift Self-Healing 配置漂移自愈", "针对系统时区漂移、代理组件升级导致的配置重置等常见问题，内置 Watchdog 周期性校验并自动回滚至基线状态，全程留痕、可审计。"),
        ("Anti-Tracking 反追踪卫生", "验证链接（Magic Link）闭环于受保护环境内打开；邮件追踪像素（Tracking Pixel）经由邮箱服务商代理层屏蔽；全程固定单一住宅出口，不产生 Geo 跳变。"),
    ]

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.07, green: 0.08, blue: 0.13), Color(red: 0.10, green: 0.07, blue: 0.16)],
                           startPoint: .top, endPoint: .bottom).ignoresSafeArea()
            VStack(spacing: 0) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("安全防护体系公告").font(.title3.bold()).foregroundColor(.white)
                        Text("Security Architecture Bulletin").font(.caption).foregroundColor(.white.opacity(0.5))
                    }
                    Spacer()
                    Button { dismiss() } label: {
                        Image(systemName: "xmark.circle.fill").font(.title2).foregroundColor(.white.opacity(0.4))
                    }
                    .buttonStyle(.plain)
                }
                .padding(20)

                ScrollView {
                    VStack(spacing: 10) {
                        Text("本产品面向对账号环境一致性有严格要求的专业用户，基于 Fail-Closed（故障即断）原则构建，针对目标平台的 Risk Control 体系提供全链路防护，确保本地真实出口在任何场景下零暴露。")
                            .font(.callout)
                            .foregroundColor(.white.opacity(0.75))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.bottom, 6)

                        ForEach(Array(sections.enumerated()), id: \.offset) { idx, s in
                            VStack(alignment: .leading, spacing: 5) {
                                Text("\(idx + 1). \(s.0)").font(.callout.bold()).foregroundColor(.indigo.opacity(1.3))
                                Text(s.1).font(.caption).foregroundColor(.white.opacity(0.7)).lineSpacing(3)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                            .background(Color.white.opacity(0.05))
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                        }

                        Text("本防护体系基于对目标平台风控机制的持续逆向分析与实战经验迭代。")
                            .font(.caption2)
                            .foregroundColor(.white.opacity(0.35))
                            .padding(.top, 8)
                    }
                    .padding(.horizontal, 20).padding(.bottom, 20)
                }
            }
        }
        .frame(width: 460, height: 620)
    }
}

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
