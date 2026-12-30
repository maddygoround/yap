import Foundation
import YapEngine

enum StreamClient {
    static let chunkSamples = 1600
    static let defaultURL = URL(string: "ws://127.0.0.1:18456/v1/stream?lang=en")!

    enum ServerEventOutcome: Equatable, Sendable {
        case continueStreaming
        case done(String)
    }

    private struct ServerEventEnvelope: Decodable {
        let type: String
        let text: String?
        let message: String?
    }

    private enum StreamStep: Sendable {
        case sender(Error?)
        case receiver(Result<String, Error>)
    }

    static func validateWebSocketURL(_ url: URL) throws {
        guard let scheme = url.scheme?.lowercased(),
              scheme == "ws" || scheme == "wss",
              url.host != nil
        else {
            throw CLIError.usage(
                "Invalid WebSocket URL '\(url.absoluteString)'. Expected a ws:// or wss:// URL with a host."
            )
        }
    }

    static func parseEventFrame(_ text: String) throws -> ServerEventOutcome {
        let envelope: ServerEventEnvelope
        do {
            envelope = try JSONDecoder().decode(ServerEventEnvelope.self, from: Data(text.utf8))
        } catch {
            throw CLIError.runtime("Invalid JSON event from server: \(error.localizedDescription)")
        }

        switch envelope.type {
        case "error":
            throw CLIError.runtime(envelope.message ?? "Server returned an error frame.")
        case "done":
            return .done(envelope.text ?? "")
        default:
            return .continueStreaming
        }
    }

    static func streamWAV(
        wavURL: URL,
        to webSocketURL: URL,
        realtime: Bool = false,
        onEvent: @escaping @Sendable (String) -> Void = { YapCLIRunner.writeStdout($0 + "\n") }
    ) async throws -> String {
        try validateWebSocketURL(webSocketURL)

        let wavData: Data
        do {
            wavData = try Data(contentsOf: wavURL)
        } catch {
            throw CLIError.runtime("Failed reading '\(wavURL.path)': \(error.localizedDescription)")
        }

        let pcm = try AudioConverter.decodeWAVTo16kMonoFloat(wavData)

        let session = URLSession(configuration: .ephemeral)
        let task = session.webSocketTask(with: webSocketURL)
        task.resume()
        defer {
            task.cancel(with: .normalClosure, reason: nil)
            session.finishTasksAndInvalidate()
        }

        let outcome = await withTaskGroup(of: StreamStep.self, returning: Result<String, Error>.self) { group in
            group.addTask {
                do {
                    while true {
                        let message = try await task.receive()
                        switch message {
                        case .string(let text):
                            onEvent(text)
                            if case .done(let transcript) = try parseEventFrame(text) {
                                return .receiver(.success(transcript))
                            }
                        case .data:
                            return .receiver(.failure(CLIError.runtime("Unexpected binary WebSocket frame from server.")))
                        @unknown default:
                            return .receiver(.failure(CLIError.runtime("Unexpected WebSocket message type from server.")))
                        }
                    }
                } catch {
                    return .receiver(.failure(error))
                }
            }

            group.addTask {
                do {
                    var offset = 0
                    while offset < pcm.count {
                        try Task.checkCancellation()
                        let end = min(offset + chunkSamples, pcm.count)
                        let chunk = encodePCMFloat32LE(pcm[offset..<end])
                        try await task.send(.data(chunk))
                        offset = end
                        if realtime {
                            try await Task.sleep(for: .milliseconds(100))
                        }
                    }
                    try Task.checkCancellation()
                    try await task.send(.string(#"{"type":"finish"}"#))
                    return .sender(nil)
                } catch {
                    return .sender(error)
                }
            }

            var sendError: Error?
            var receiverResult: Result<String, Error>?

            for await step in group {
                switch step {
                case .receiver(let result):
                    receiverResult = result
                    group.cancelAll()
                case .sender(let error):
                    if let error {
                        sendError = error
                    }
                }
            }

            if let receiverResult {
                switch receiverResult {
                case .success(let transcript):
                    if let sendError, !(sendError is CancellationError) {
                        return .failure(CLIError.runtime("WebSocket send failed: \(sendError.localizedDescription)"))
                    }
                    return .success(transcript)
                case .failure(let error):
                    return .failure(error)
                }
            }

            if let sendError {
                return .failure(CLIError.runtime("WebSocket send failed: \(sendError.localizedDescription)"))
            }
            return .failure(CLIError.runtime("WebSocket stream closed before receiving done event."))
        }

        return try outcome.get()
    }

    private static func encodePCMFloat32LE(_ samples: ArraySlice<Float>) -> Data {
        var data = Data(capacity: samples.count * MemoryLayout<UInt32>.size)
        for sample in samples {
            var bits = sample.bitPattern.littleEndian
            withUnsafeBytes(of: &bits) { data.append(contentsOf: $0) }
        }
        return data
    }
}
