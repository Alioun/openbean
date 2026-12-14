// SPDX-License-Identifier: Apache-2.0

#if os(macOS)
import Darwin
import Foundation

/// 用用户的 shell 跑一条命令，等它结束；超时或任务取消时杀掉整个进程组。
///
/// 从访达打开的 App 只有最小的 PATH，用户还常把 claude / codex 包在 shell 函数或别名里，
/// 所以默认用登录 shell 的交互模式（`$SHELL -l -i -c`），和用户在终端里敲的一样。
/// 子进程开新会话（setsid）：没有控制终端，交互式 shell 不会去抢终端（测试从终端跑时会被 SIGTTOU 停住）；
/// 进程组号就是它的 pid，超时时一次杀掉 shell 和它启动的命令。
/// 标准输入、输出都接 /dev/null：shell 启动时的输出不混进结果，命令自己把输入输出重定向到临时文件。
public struct ShellRunner: Sendable {
    /// 放在命令前面的启动参数，例如 ["/bin/zsh", "-l", "-i", "-c"]
    public var launcher: [String]
    /// 先礼后兵：SIGTERM 之后等多久再 SIGKILL
    public var killGrace: TimeInterval = 3

    public init(launcher: [String]) {
        self.launcher = launcher
    }

    /// 用户的登录 shell（交互式）
    public static var userShell: ShellRunner {
        ShellRunner(launcher: [loginShellPath, "-l", "-i", "-c"])
    }

    static var loginShellPath: String {
        if let s = ProcessInfo.processInfo.environment["SHELL"], s.hasPrefix("/") { return s }
        if let pw = getpwuid(getuid()), let sh = pw.pointee.pw_shell, case let s = String(cString: sh), s.hasPrefix("/") { return s }
        return "/bin/zsh"
    }

    public enum Failure: Error, Equatable {
        case spawn(Int32)
    }

    /// 跑 command，返回退出码（被信号杀掉时是 128 + 信号）。超时抛 URLError(.timedOut)，取消抛 CancellationError
    public func run(_ command: String, environment extra: [String: String], timeout: TimeInterval) async throws -> Int32 {
        var env = ProcessInfo.processInfo.environment
        for (k, v) in extra { env[k] = v }
        let pid = try Self.spawn(launcher + [command], environment: env)
        let group = ProcessGroup(pid: pid, grace: killGrace)
        let timer = Task {
            try await Task.sleep(for: .seconds(timeout))
            group.terminate(timedOut: true)
        }
        let status = await withTaskCancellationHandler {
            await Self.waitForExit(pid)
        } onCancel: {
            group.terminate(timedOut: false)
        }
        timer.cancel()
        if group.timedOut { throw URLError(.timedOut) }
        try Task.checkCancellation()
        return status
    }

    /// Run a line-oriented client over an isolated duplex stream. A closed CLI must
    /// report an error to the caller instead of delivering SIGPIPE to the app.
    func exchange<T: Sendable>(_ command: String, environment extra: [String: String], timeout: TimeInterval,
                               operation: @escaping @Sendable (FileHandle) throws -> T) async throws -> T {
        try Task.checkCancellation()
        var sockets: [Int32] = [-1, -1]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &sockets) == 0 else { throw Failure.spawn(errno) }
        let parent = FileHandle(fileDescriptor: sockets[0], closeOnDealloc: true)
        let child = FileHandle(fileDescriptor: sockets[1], closeOnDealloc: true)
        var on: Int32 = 1
        guard setsockopt(parent.fileDescriptor, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout.size(ofValue: on))) == 0
        else { throw Failure.spawn(errno) }
        let env = ProcessInfo.processInfo.environment.merging(extra) { $1 }
        let pid = try Self.spawn(launcher + [command], environment: env, stream: child.fileDescriptor)
        try? child.close()
        let group = ProcessGroup(pid: pid, grace: killGrace)
        let timer = Task {
            try await Task.sleep(for: .seconds(timeout))
            shutdown(parent.fileDescriptor, SHUT_RDWR)
            group.terminate(timedOut: true)
        }
        let result: Result<T, Error> = await withTaskCancellationHandler {
            let reply: Result<T, Error> = await withCheckedContinuation { continuation in
                Thread.detachNewThread {
                    continuation.resume(returning: Result { try operation(parent) })
                }
            }
            shutdown(parent.fileDescriptor, SHUT_RDWR)
            if case .failure = reply { group.terminate(timedOut: false) }
            _ = await Self.waitForExit(pid)
            return reply
        } onCancel: {
            shutdown(parent.fileDescriptor, SHUT_RDWR)
            group.terminate(timedOut: false)
        }
        timer.cancel()
        try Task.checkCancellation()
        if group.timedOut { throw URLError(.timedOut) }
        return try result.get()
    }

    static func spawn(_ argv: [String], environment: [String: String], stream: Int32? = nil) throws -> pid_t {
        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        // 新会话；信号恢复默认、不屏蔽（App 忽略的 SIGPIPE 不传给子进程）；除了 0、1、2 都不继承
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_CLOEXEC_DEFAULT))
        var all = sigset_t()
        sigfillset(&all)
        posix_spawnattr_setsigdefault(&attr, &all)
        var none = sigset_t()
        sigemptyset(&none)
        posix_spawnattr_setsigmask(&attr, &none)

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        if let stream {
            posix_spawn_file_actions_adddup2(&actions, stream, STDIN_FILENO)
            posix_spawn_file_actions_adddup2(&actions, stream, STDOUT_FILENO)
        } else {
            posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
            posix_spawn_file_actions_addopen(&actions, 1, "/dev/null", O_WRONLY, 0)
        }
        posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0)

        let cArgs = argv.map { strdup($0) } + [nil]
        let cEnv = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer {
            cArgs.forEach { free($0) }
            cEnv.forEach { free($0) }
        }
        var pid: pid_t = 0
        let rc = posix_spawn(&pid, argv[0], &actions, &attr, cArgs, cEnv)
        guard rc == 0 else { throw Failure.spawn(rc) }
        return pid
    }

    /// 在单独的线程里阻塞地等子进程结束并回收它
    static func waitForExit(_ pid: pid_t) async -> Int32 {
        await withCheckedContinuation { c in
            Thread.detachNewThread {
                var status: Int32 = 0
                while waitpid(pid, &status, 0) == -1 && errno == EINTR {}
                c.resume(returning: exitCode(status))
            }
        }
    }

    /// waitpid 的状态翻成退出码（WIFEXITED / WEXITSTATUS 在 Swift 里没有）
    static func exitCode(_ status: Int32) -> Int32 {
        let signal = status & 0x7f
        return signal == 0 ? (status >> 8) & 0xff : 128 + signal
    }

    /// 杀进程组：先 SIGTERM，过一会儿还在就 SIGKILL
    final class ProcessGroup: @unchecked Sendable {
        let pid: pid_t
        let grace: TimeInterval
        private let lock = NSLock()
        private var sent = false
        private var timedOutFlag = false

        init(pid: pid_t, grace: TimeInterval) {
            self.pid = pid
            self.grace = grace
        }

        var timedOut: Bool { lock.withLock { timedOutFlag } }

        func terminate(timedOut: Bool) {
            let first: Bool = lock.withLock {
                if timedOut { timedOutFlag = true }
                defer { sent = true }
                return !sent
            }
            guard first else { return }
            kill(-pid, SIGTERM)
            let pid = pid
            DispatchQueue.global().asyncAfter(deadline: .now() + grace) { kill(-pid, SIGKILL) }
        }
    }
}
#endif
