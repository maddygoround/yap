import Foundation
import Testing
import YapEngine

private struct CLIRunResult {
    let exitCode: Int32
    let stdout: String
    let stderr: String
}

private enum CLISmokeError: Error, CustomStringConvertible {
    case message(String)

    var description: String {
        switch self {
        case .message(let text):
            return text
        }
    }
}

private final class BundleAnchor {}

private func yapBinaryURL() throws -> URL {
    let productsDirectory = Bundle(for: BundleAnchor.self).bundleURL.deletingLastPathComponent()
    let fm = FileManager.default
    for candidateName in ["yap", "YapCLI"] {
        let candidate = productsDirectory.appendingPathComponent(candidateName)
        if fm.isExecutableFile(atPath: candidate.path) {
            return candidate
        }
    }

    throw CLISmokeError.message(
        "Could not locate built yap/YapCLI executable in: \(productsDirectory.path)"
    )
}

private func runProcess(executable: URL, arguments: [String]) throws -> CLIRunResult {
    let stdoutPipe = Pipe()
    let stderrPipe = Pipe()

    let process = Process()
    process.executableURL = executable
    process.arguments = arguments
    process.standardOutput = stdoutPipe
    process.standardError = stderrPipe

    try process.run()

    let group = DispatchGroup()
    final class DataBox: @unchecked Sendable {
        var data = Data()
    }
    let stdoutBox = DataBox()
    let stderrBox = DataBox()

    group.enter()
    DispatchQueue.global(qos: .userInitiated).async {
        stdoutBox.data = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        group.leave()
    }

    stderrBox.data = stderrPipe.fileHandleForReading.readDataToEndOfFile()
    group.wait()
    process.waitUntilExit()

    return CLIRunResult(
        exitCode: process.terminationStatus,
        stdout: String(decoding: stdoutBox.data, as: UTF8.self),
        stderr: String(decoding: stderrBox.data, as: UTF8.self)
    )
}

private func withTemporarySpeechWAV(_ body: (URL) throws -> Void) throws {
    let fm = FileManager.default
    let tempDir = fm.temporaryDirectory
        .appendingPathComponent("yap-cli-smoke-\(UUID().uuidString)", isDirectory: true)
    try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: tempDir) }

    let aiffURL = tempDir.appendingPathComponent("sample.aiff")
    let wavURL = tempDir.appendingPathComponent("sample.wav")

    let sayResult = try runProcess(
        executable: URL(fileURLWithPath: "/usr/bin/say"),
        arguments: ["-o", aiffURL.path, "Hello world, testing the yap command line tool."]
    )
    guard sayResult.exitCode == 0 else {
        throw CLISmokeError.message("say failed (\(sayResult.exitCode)): \(sayResult.stderr)")
    }

    let convertResult = try runProcess(
        executable: URL(fileURLWithPath: "/usr/bin/afconvert"),
        arguments: ["-f", "WAVE", "-d", "LEI16@16000", "-c", "1", aiffURL.path, wavURL.path]
    )
    guard convertResult.exitCode == 0 else {
        throw CLISmokeError.message("afconvert failed (\(convertResult.exitCode)): \(convertResult.stderr)")
    }

    try body(wavURL)
}

@Suite(.serialized)
struct CLISmokeTests {
    @Test
    func testTranscribeCommandOutputsJSONWithTextAndWords() throws {
        let binaryURL = try yapBinaryURL()

        try withTemporarySpeechWAV { wavURL in
            let result = try runProcess(
                executable: binaryURL,
                arguments: ["transcribe", wavURL.path, "--lang", "en", "--json"]
            )

            #expect(result.exitCode == 0, "Expected exit 0, got \(result.exitCode). stderr: \(result.stderr)")
            let data = Data(result.stdout.utf8)
            let decoded = try JSONDecoder().decode(TranscriptionResult.self, from: data)
            #expect(decoded.text.lowercased().contains("hello"))
            #expect(!decoded.words.isEmpty)
            #expect(decoded.language == "en")
            #expect(decoded.durationSec > 0)
        }
    }

    @Test
    func testTranscribeInvalidLanguageExitsNonZero() throws {
        let binaryURL = try yapBinaryURL()

        try withTemporarySpeechWAV { wavURL in
            let result = try runProcess(
                executable: binaryURL,
                arguments: ["transcribe", wavURL.path, "--lang", "invalid_lang"]
            )

            #expect(result.exitCode != 0)
            #expect(result.stderr.lowercased().contains("unsupported language"))
        }
    }
}
