// SPDX-License-Identifier: Apache-2.0

@testable import OpenBeanVoice
import XCTest

final class SentenceRecognizerTests: XCTestCase {
    #if os(macOS)
    func testIncompleteParakeetFailsOnlyForRecordings() throws {
        let models = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: models) }
        func stub(_ path: String) throws {
            let url = models.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data([1]).write(to: url)
        }

        func expectMissing(_ path: String, _ make: @autoclosure () throws -> SentenceRecognizer) {
            XCTAssertThrowsError(try make()) { error in
                guard case VoiceError.missingModel(let missing) = error else { return XCTFail("\(error)") }
                XCTAssertEqual(missing, models.appendingPathComponent(path).path)
            }
        }

        try stub("vad/silero_vad.onnx")
        try stub("sensevoice/tokens.txt")
        expectMissing("sensevoice/model.int8.onnx", try SentenceRecognizer.forRecording(modelsDir: models))
        let files = ["tokens.txt", "encoder.int8.onnx", "decoder.int8.onnx", "joiner.int8.onnx"]
        for file in files { try stub("parakeet/\(file)") }
        expectMissing("sensevoice/model.int8.onnx", try SentenceRecognizer(modelsDir: models))
        for file in files {
            let path = "parakeet/\(file)"
            try FileManager.default.removeItem(at: models.appendingPathComponent(path))
            expectMissing(path, try SentenceRecognizer.forRecording(modelsDir: models))
            try stub(path)
        }
    }

    func testRecordingKeepsGermanAndEnglish() throws {
        let models = ProcessInfo.processInfo.environment["OPENBEAN_TEST_MODELS"].map { URL(fileURLWithPath: $0) } ?? TTS.models
        let wavs = models.appendingPathComponent("parakeet/test_wavs")
        let de = wavs.appendingPathComponent("de.wav"), en = wavs.appendingPathComponent("en.wav")
        guard FileManager.default.fileExists(atPath: de.path), FileManager.default.fileExists(atPath: en.path) else {
            throw XCTSkip("没有 Parakeet 测试语音")
        }

        let r = try SentenceRecognizer.forRecording(modelsDir: models)
        r.keepSamples = true
        var sentences = try r.accept(AudioFile16k.samples(de))
        sentences += r.accept([Float](repeating: 0, count: SentenceRecognizer.sampleRate))
        sentences += try r.accept(AudioFile16k.samples(en))
        sentences += r.flush()
        let german = try XCTUnwrap(sentences.first { $0.text.lowercased().contains("die wurst hat zwei") })
        let english = try XCTUnwrap(sentences.first { $0.text.lowercased().contains("your country") })
        XCTAssertLessThan(german.end, english.start)
        XCTAssertFalse(try XCTUnwrap(german.samples).isEmpty)
    }
    #endif

    /// 用系统 TTS 现场合成两句话，中间停 1 秒，按 100 ms 一块喂进去
    func testTwoSentencesFromSpeech() throws {
        guard FileManager.default.fileExists(atPath: TTS.models.appendingPathComponent("sensevoice/model.int8.onnx").path) else {
            throw XCTSkip("没有模型")
        }
        var samples: [Float] = []
        for text in ["请帮我把这份报告发给张经理，顺便抄送财务部门。", "这个周末天气不错，我打算带孩子去公园放风筝。"] {
            samples += try TTS.say("Tingting", text)
            samples += [Float](repeating: 0, count: 16000)
        }

        let r = try SentenceRecognizer(modelsDir: TTS.models)
        var got: [SentenceRecognizer.Sentence] = []
        for start in stride(from: 0, to: samples.count, by: 1600) {
            got += r.accept(Array(samples[start..<min(start + 1600, samples.count)]))
        }
        got += r.flush()
        let text = got.map(\.text).joined()
        print(got.map { String(format: "[%.2f–%.2f s, %.0f ms] %@", $0.start, $0.end, $0.decodeMs, $0.text) }.joined(separator: "\n"))
        XCTAssertEqual(got.count, 2)
        XCTAssertTrue(text.contains("张经理"), text)
        XCTAssertTrue(text.contains("放风筝"), text)
    }
}
