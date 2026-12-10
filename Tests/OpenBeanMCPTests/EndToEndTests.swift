// SPDX-License-Identifier: Apache-2.0

import Foundation
import OpenBeanLibrary
@testable import OpenBeanMCP
import XCTest

/// 起真实的 openbean-mcp 进程，指向临时假录音库，经 stdin/stdout 走一遍 initialize → tools/list → tools/call
final class EndToEndTests: XCTestCase {
    private var binary: URL {
        // swift test 把可执行文件和 .xctest 放在同一个构建目录
        Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appendingPathComponent("openbean-mcp")
    }

    func testStdioSession() throws {
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: binary.path), "没有编出 openbean-mcp：\(binary.path)")
        let fx = try Fixture()
        defer { fx.remove() }

        let p = Process()
        p.executableURL = binary
        p.arguments = ["--library", fx.root.path]
        var env = ProcessInfo.processInfo.environment
        env["TZ"] = "Asia/Shanghai"
        env.removeValue(forKey: "OPENBEAN_LIBRARY")
        p.environment = env
        let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
        p.standardInput = stdin
        p.standardOutput = stdout
        p.standardError = stderr
        try p.run()

        let lines = [
            #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"e2e","version":"1"}}}"#,
            #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#,
            #"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#,
            #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"search_recordings","arguments":{"query":"预算"}}}"#,
            #"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"get_recording","arguments":{"id":999}}}"#,
            "this is not json",
            #"{"jsonrpc":"2.0","id":5,"method":"ping"}"#,
        ]
        stdin.fileHandleForWriting.write(Data((lines.joined(separator: "\n") + "\n").utf8))
        try stdin.fileHandleForWriting.close()  // 关掉 stdin，服务应自己退出

        let output = stdout.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        XCTAssertEqual(p.terminationStatus, 0)
        let log = String(decoding: stderr.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        XCTAssertTrue(log.contains(fx.folder.path), log)

        let replies = String(decoding: output, as: UTF8.self).split(separator: "\n").map(String.init)
        XCTAssertEqual(replies.count, 6, "通知不回复，其余每条一行：\(replies)")
        let msgs = try replies.map { try XCTUnwrap(JSON.parse($0), $0) }
        XCTAssertEqual(msgs.map { $0["id"] }, [1, 2, 3, 4, .null, 5])
        XCTAssertEqual(msgs[0]["result"]?["protocolVersion"], "2025-11-25")
        XCTAssertEqual(msgs[1]["result"]?["tools"]?.array?.count, LibraryTools.names.count)
        let search = try XCTUnwrap(msgs[2]["result"])
        XCTAssertEqual(search["isError"], false)
        XCTAssertEqual(search["structuredContent"]?["results"]?.array?.first?["id"], 1001)
        XCTAssertTrue(search["content"]?.array?.first?["text"]?.string?.contains("[00:03]") ?? false)
        XCTAssertEqual(search["structuredContent"]?["time_zone"], "Asia/Shanghai")
        XCTAssertEqual(msgs[3]["result"]?["isError"], true)
        XCTAssertEqual(msgs[4]["error"]?["code"], -32700)
        XCTAssertEqual(msgs[5]["result"], [:])
    }

    /// 写摘要：设置开着时写进临时库，关着时回工具错误、不写。--library 指向的库不属于哪个 App，不会去通知或启动 App
    func testSaveSummaryHonoursTheSetting() throws {
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: binary.path), "没有编出 openbean-mcp：\(binary.path)")
        for allowed in [false, true] {
            let fx = try Fixture()
            defer { fx.remove() }
            let p = Process()
            p.executableURL = binary
            p.arguments = ["--library", fx.root.path]
            var env = ProcessInfo.processInfo.environment
            env["OPENBEAN_AGENT_ACTIONS"] = allowed ? "1" : "0"
            env.removeValue(forKey: "OPENBEAN_LIBRARY")
            p.environment = env
            let stdin = Pipe(), stdout = Pipe()
            p.standardInput = stdin
            p.standardOutput = stdout
            p.standardError = Pipe()
            try p.run()
            let lines = [
                #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"e2e","version":"1"}}}"#,
                #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"save_summary","arguments":{"id":1002,"title":"买牛奶","summary":"提醒自己买牛奶。","key_points":["买牛奶"],"action_items":[]}}}"#,
                #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"list_recordings","arguments":{"needs_summary":true}}}"#,
            ]
            stdin.fileHandleForWriting.write(Data((lines.joined(separator: "\n") + "\n").utf8))
            try stdin.fileHandleForWriting.close()
            let output = stdout.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            XCTAssertEqual(p.terminationStatus, 0)
            let msgs = try String(decoding: output, as: UTF8.self).split(separator: "\n").map { try XCTUnwrap(JSON.parse(String($0))) }
            XCTAssertEqual(msgs.count, 3)
            let save = try XCTUnwrap(msgs[1]["result"])
            XCTAssertEqual(save["isError"], .bool(!allowed), save.serialized)
            let summary = RecordingLibrary(folder: fx.folder).summary(1002).value
            if allowed {
                XCTAssertEqual(summary?.model, "agent: e2e")
                XCTAssertEqual(save["structuredContent"]?["app_notified"], false)
                XCTAssertEqual(msgs[2]["result"]?["structuredContent"]?["total"], 0)
            } else {
                XCTAssertNil(summary)
                XCTAssertTrue(save["content"]?.array?.first?["text"]?.string?.contains("Settings") ?? false)
                XCTAssertEqual(msgs[2]["result"]?["structuredContent"]?["total"], 1)
            }
        }
    }

    /// agent 当大模型：真进程从临时库的队列取请求、写回复；提示词能列出、能取
    func testAgentLLMRequestsOverStdio() throws {
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: binary.path), "没有编出 openbean-mcp：\(binary.path)")
        let fx = try Fixture()
        defer { fx.remove() }
        let queue = AgentLLMQueue(library: fx.folder)
        let request = AgentLLMQueue.Request(createdAt: Date(), expiresAt: Date().addingTimeInterval(600), purpose: "diary 2026-11-12",
                                            messages: [.init(role: "system", content: "Reply with ONE JSON object."),
                                                       .init(role: "user", content: "S1 周会")],
                                            responseSchema: #"{"type":"object"}"#, maxTokens: 1000, temperature: 0.2)
        try queue.submit(request)

        let p = Process()
        p.executableURL = binary
        p.arguments = ["--library", fx.root.path]
        var env = ProcessInfo.processInfo.environment
        env["OPENBEAN_AGENT_ACTIONS"] = "1"
        env.removeValue(forKey: "OPENBEAN_LIBRARY")
        p.environment = env
        let stdin = Pipe(), stdout = Pipe()
        p.standardInput = stdin
        p.standardOutput = stdout
        p.standardError = Pipe()
        try p.run()
        let lines = [
            #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"e2e","version":"1"}}}"#,
            #"{"jsonrpc":"2.0","id":2,"method":"prompts/list"}"#,
            #"{"jsonrpc":"2.0","id":3,"method":"prompts/get","params":{"name":"write_heart_diary","arguments":{"date":"2026-11-12"}}}"#,
            #"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"next_llm_request","arguments":{"wait_seconds":0}}}"#,
            #"{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"answer_llm_request","arguments":{"id":"\#(request.id)","text":"{\"overview\":\"开了周会。\"}"}}}"#,
            #"{"jsonrpc":"2.0","id":6,"method":"tools/call","params":{"name":"next_llm_request","arguments":{"wait_seconds":1}}}"#,
            // --library 指向的库不属于哪个 App：write_diary 找不到 App，什么都不做
            #"{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"write_diary","arguments":{"date":"2026-11-12"}}}"#,
        ]
        stdin.fileHandleForWriting.write(Data((lines.joined(separator: "\n") + "\n").utf8))
        try stdin.fileHandleForWriting.close()
        let output = stdout.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        XCTAssertEqual(p.terminationStatus, 0)
        let msgs = try String(decoding: output, as: UTF8.self).split(separator: "\n").map { try XCTUnwrap(JSON.parse(String($0))) }
        XCTAssertEqual(msgs.count, 7)
        XCTAssertNotNil(msgs[0]["result"]?["capabilities"]?["prompts"])
        XCTAssertEqual(msgs[1]["result"]?["prompts"]?.array?.first?["name"], "write_heart_diary")
        XCTAssertTrue(msgs[2]["result"]?["messages"]?.array?.first?["content"]?["text"]?.string?.contains("write_diary with date 2026-11-12") ?? false)
        XCTAssertEqual(msgs[3]["result"]?["structuredContent"]?["id"], .string(request.id), msgs[3].serialized)
        XCTAssertEqual(msgs[4]["result"]?["isError"], false, msgs[4].serialized)
        XCTAssertEqual(msgs[5]["result"]?["structuredContent"]?["pending"], false)
        XCTAssertEqual(msgs[6]["result"]?["isError"], true)
        XCTAssertEqual(queue.reply(request.id)?.text, #"{"overview":"开了周会。"}"#)
        XCTAssertEqual(queue.reply(request.id)?.model, "agent: e2e")
        XCTAssertTrue(queue.agentAttached())
    }

    func testHelpAndBadOption() throws {
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: binary.path))
        func run(_ args: [String]) throws -> Int32 {
            let p = Process()
            p.executableURL = binary
            p.arguments = args
            p.standardOutput = Pipe()
            p.standardError = Pipe()
            p.standardInput = FileHandle.nullDevice
            try p.run()
            p.waitUntilExit()
            return p.terminationStatus
        }
        XCTAssertEqual(try run(["--help"]), 0)
        XCTAssertEqual(try run(["--bogus"]), 2)
        XCTAssertEqual(try run(["--library"]), 2)
        // stdin 一开始就是空的：直接退出
        XCTAssertEqual(try run(["--library", "/nonexistent"]), 0)
    }
}
