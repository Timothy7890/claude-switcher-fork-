import AppKit
import SwiftUI

@main
struct LauncherTests {
    @MainActor static func main() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.appearance = NSAppearance(named: .darkAqua)
        app.finishLaunching()
        let vm = VM()
        let fields = ["代理内核", "TUN网卡", "出口IP", "IP一致", "时区", "地区", "IPv6",
                      "DNS", "WebRTC", "保镖", "规则置顶", "客户端语言", "ASN属性", "生态可达性"]
        let report = fields.map { $0 + "=ok" }.joined(separator: "\n")
        vm.applyChecks(report)
        precondition(vm.rows.count == 14 && vm.rows.allSatisfy { $0.state == .ok })
        vm.applyChecks(report + "\n地区=ok")
        precondition(vm.rows.contains { $0.state == .fail })
        vm.applyChecks("代理内核=ok\n时区=:\n")
        precondition(vm.rows.contains { $0.state == .pending } && vm.rows.contains { $0.state == .fail })
        vm.applyChecks(report.replacingOccurrences(of: "ASN属性=ok", with: "ASN属性=warn:未知"))
        precondition(vm.rows.filter { $0.state == .warn }.count == 1)
        let fake = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("ChatGPT.app")
        defer { try? FileManager.default.removeItem(at: fake.deletingLastPathComponent()) }
        vm.chatPathOverride = fake.path
        var calls = 0
        var completion: ((String?) -> Void)?
        vm.openChat = { url, done in
            precondition(url.path == fake.path)
            calls += 1
            completion = done
        }
        vm.phase = .ready
        vm.launchChatGPT()
        precondition(calls == 0 && !vm.launchError.isEmpty && vm.chatGPTURL == nil)
        let binary = fake.appendingPathComponent("Contents/MacOS/Fixture")
        try FileManager.default.createDirectory(at: binary.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(atPath: "/usr/bin/true", toPath: binary.path)
        let info = ["CFBundleExecutable":"Fixture","CFBundleIdentifier":"test.fixture.launcher","CFBundlePackageType":"APPL"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: fake.appendingPathComponent("Contents/Info.plist"))
        vm.detectInstalledApps()
        precondition(vm.chatGPTURL != nil)
        for phase in [Phase.failed, .checking, .fixing, .switching] {
            vm.phase = phase
            vm.launchChatGPT()
            precondition(calls == 0)
        }
        vm.phase = .ready
        vm.launchChatGPT()
        vm.launchChatGPT()
        precondition(calls == 1 && vm.phase == .switching)
        completion?("模拟错误")
        precondition(vm.phase == .ready && vm.launchError.contains("模拟错误"))
        vm.launchChatGPT()
        completion?(nil)
        precondition(calls == 2 && vm.phase == .ready && vm.launchError.isEmpty && vm.toast.contains("ChatGPT"))
        print("PASS checks, missing app, blocked states, repeated click, launch error and success")
        guard CommandLine.arguments.count > 1 else { return }
        let dir = URL(fileURLWithPath: CommandLine.arguments[1])
        vm.current = "A"
        vm.chatPathOverride = nil
        vm.detectInstalledApps()
        vm.applyChecks(report)
        vm.toast = ""
        vm.lastCheck = Date()
        for state in ["ready", "checking", "failed", "missing"] {
            if state == "checking" { vm.phase = .checking; vm.lastCheck = nil }
            if state == "failed" {
                vm.lastCheck = Date()
                vm.phase = .failed
                vm.applyChecks(report.replacingOccurrences(of: "DNS=ok", with: "DNS=fail:无法获取结果"))
            }
            if state == "missing" { vm.chatGPTURL = nil; vm.phase = .ready; vm.applyChecks(report) }
            let view = NSHostingView(rootView: ContentView(model: vm, autoRefresh: false, expanded: state == "failed"))
            view.frame.size = view.fittingSize
            view.layoutSubtreeIfNeeded()
            print(state,view.bounds.size)
            guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { fatalError() }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])!.write(to: dir.appendingPathComponent(state + ".png"))
        }
    }
}
