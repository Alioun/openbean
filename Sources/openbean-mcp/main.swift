// SPDX-License-Identifier: Apache-2.0

// openbean-mcp：MCP 服务（stdio），让你自己的 agent 读本机的 OpenBean 录音库。
// 由 agent 启动、经 stdin/stdout 按行收发 JSON-RPC，stdin 关闭就退出；日志只写 stderr。
// 不碰蓝牙、不联网、不提供音频，也不读语音输入记录（dictation.json）。
// 用户在 App 里允许后，可以写摘要（summary.json）、请正在运行的 App 同步；从不启动 App。

import AppKit
import Foundation
import OpenBeanLibrary
import OpenBeanMCP

let usage = """
    openbean-mcp — MCP server (stdio) for the OpenBean recording library

    Usage: openbean-mcp [--dev | --library <path>]

      (no option)       the OpenBean app's library: ~/Library/Application Support/openbean
                        (inside OpenBean Dev.app: …/openbean-dev)
      --dev             the OpenBean Dev build's library: ~/Library/Application Support/openbean-dev
      --library <path>  any data folder or its Library folder (also: OPENBEAN_LIBRARY=<path>)
      --version, --help

    Started by an MCP client (Claude Code, Claude Desktop, Cursor…), e.g.
      claude mcp add --transport stdio --scope user openbean -- "<path to openbean-mcp>"
    """

func log(_ s: String) {
    FileHandle.standardError.write(Data(("openbean-mcp: " + s + "\n").utf8))
}

var args = Array(CommandLine.arguments.dropFirst())
var dev = false
var path: String?
while !args.isEmpty {
    let a = args.removeFirst()
    switch a {
    case "--dev": dev = true
    case "--library":
        guard !args.isEmpty else { log("--library needs a path"); exit(2) }
        path = args.removeFirst()
    case "--help", "-h": print(usage); exit(0)
    case "--version": print(appVersion()); exit(0)
    default: log("unknown option \(a)\n\n\(usage)"); exit(2)
    }
}

/// 在 App 包里时用 App 的版本号
func appVersion() -> String {
    let exe = URL(fileURLWithPath: CommandLine.arguments[0])
    if let app = LibraryLocation.enclosingBundle(Bundle.main.executableURL ?? exe),
       let v = Bundle(url: app)?.infoDictionary?["CFBundleShortVersionString"] as? String { return v }
    return "dev"
}

let location = LibraryLocation.resolve(path: path, dev: dev, environment: ProcessInfo.processInfo.environment,
                                       executable: Bundle.main.executableURL)
/// 这个库属于哪个 App（正式版 dev.openbean.app，开发版 dev.openbean.app.dev；
/// --library 指定的库算所在 .app 的，不在 .app 里就没有）。App 的偏好设置存在同名的域里
let appBundleID: String? = {
    switch location.flavor {
    case .release: return "dev.openbean.app"
    case .dev: return "dev.openbean.app.dev"
    case .custom: return Bundle.main.executableURL.flatMap(LibraryLocation.enclosingBundleIdentifier)
    }
}()
let appDefaults: UserDefaults? = appBundleID.flatMap { UserDefaults(suiteName: $0) }

/// 一天从几点开始：和 App 设置里的一样。环境变量 OPENBEAN_DAY_START_HOUR 优先；读不到就用 4
func dayStartHour() -> Int {
    let env = ProcessInfo.processInfo.environment
    if let v = env["OPENBEAN_DAY_START_HOUR"].flatMap(Int.init), (0...23).contains(v) { return v }
    if let d = appDefaults, d.object(forKey: "dayStartHour") != nil {
        let v = d.integer(forKey: "dayStartHour")
        if (0...23).contains(v) { return v }
    }
    return 4
}

/// 「允许 Agent 读取心力模式录音的原文」（App 设置 → 心力模式，默认关）。每次调用时读一次，App 里改了马上生效。
/// 环境变量 OPENBEAN_HEART_TRANSCRIPTS=1/0 优先；读不到 App 的设置就按默认（不给）
func heartTranscriptsAllowed() -> Bool {
    if let v = ProcessInfo.processInfo.environment["OPENBEAN_HEART_TRANSCRIPTS"] { return v == "1" || v.lowercased() == "true" }
    guard let d = appDefaults else { return ModeDefaults.heartAgentTranscriptsDefault }
    d.synchronize() // 另一个进程（App）写的值：先和偏好设置服务同步一下
    return ModeDefaults(defaults: d).heartAgentTranscripts
}

/// 「允许 Agent 写摘要、开始同步」（App 设置 → For agents，默认关）。和上面一样每次调用时读；环境变量 OPENBEAN_AGENT_ACTIONS=1/0 优先
func agentActionsAllowed() -> Bool {
    if let v = ProcessInfo.processInfo.environment["OPENBEAN_AGENT_ACTIONS"] { return v == "1" || v.lowercased() == "true" }
    guard let d = appDefaults else { return false }
    d.synchronize()
    return d.bool(forKey: ModeKeys.agentActions)
}

/// 把链接交给已经在运行的 App。没在运行就什么都不做：从这里启动的 App 会继承 agent 的环境变量（里面可能有 API Key）
func deliverToApp(_ url: URL) -> AppDelivery {
    guard let id = appBundleID,
          let app = NSRunningApplication.runningApplications(withBundleIdentifier: id).first(where: { !$0.isTerminated }),
          let bundle = app.bundleURL else { return .notRunning }
    let config = NSWorkspace.OpenConfiguration()
    config.activates = false
    config.addsToRecentItems = false
    let done = DispatchSemaphore(value: 0)
    var failure: String?
    // 指定那个正在运行的 App：正式版和开发版都认 openbean://，按链接前缀交给系统可能落到另一个
    NSWorkspace.shared.open([url], withApplicationAt: bundle, configuration: config) { _, error in
        failure = error?.localizedDescription
        done.signal()
    }
    guard done.wait(timeout: .now() + 5) == .success else { return .failed("no answer within 5 seconds") }
    return failure.map(AppDelivery.failed) ?? .delivered
}

let tools = LibraryTools(location: location, dayStartHour: dayStartHour(), heartTranscriptsAllowed: heartTranscriptsAllowed,
                         agentActionsAllowed: agentActionsAllowed, deliver: deliverToApp)
let server = MCPServer(tools: tools, version: appVersion())
log("\(appVersion()), library \(location.folder.path) (\(location.flavor.rawValue)), day starts at \(dayStartHour()):00, "
    + "Heart mode transcripts \(heartTranscriptsAllowed() ? "shared" : "private"), "
    + "agent summaries and sync \(agentActionsAllowed() ? "allowed" : "off")"
    + (RecordingLibrary(folder: location.folder).exists ? "" : " — not found yet"))

// 客户端提前关了管道时，写 stdout 不要被 SIGPIPE 直接杀掉，按出错退出
signal(SIGPIPE, SIG_IGN)
let out = FileHandle.standardOutput
while let line = readLine(strippingNewline: true) {
    guard let reply = server.handle(line: line) else { continue }
    do {
        try out.write(contentsOf: Data((reply + "\n").utf8))
    } catch {
        log("stdout closed: \(error)")
        exit(0)
    }
}
