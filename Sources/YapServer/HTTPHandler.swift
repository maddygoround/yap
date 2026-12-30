import Dispatch
import Foundation
import NIOCore
import NIOFoundationCompat
import NIOHTTP1
import NIOWebSocket
import YapEngine

private struct HealthResponse: Encodable {
    let status: String
    let modelLoaded: Bool
    let languages: [String]
    let tinyasrVersion: UInt32

    private enum CodingKeys: String, CodingKey {
        case status
        case modelLoaded = "model_loaded"
        case languages
        case tinyasrVersion = "tinyasr_version"
    }
}

private struct ModelsResponse: Encodable {
    let languages: [String]
    let chunkMs: UInt32
    let hasParagraphModel: Bool
    let tinyasrVersion: UInt32

    private enum CodingKeys: String, CodingKey {
        case languages
        case chunkMs = "chunk_ms"
        case hasParagraphModel = "has_paragraph_model"
        case tinyasrVersion = "tinyasr_version"
    }
}

private struct ErrorResponse: Encodable {
    let error: String
}

private enum AudioInputKind: Sendable {
    case wav
    case rawPCM(AudioSampleFormat)
}

private struct TranscribeRequest: Sendable {
    let language: String
    let beam: UInt32
    let inputKind: AudioInputKind
    let context: ContextBias?
    let keepAlive: Bool
}

private enum PendingAction {
    case json(status: HTTPResponseStatus, body: Data, keepAlive: Bool, allowHeader: String? = nil)
}

private enum RequestState {
    case idle
    case ready(PendingAction)
    case collecting(TranscribeRequest, ByteBuffer)
    case ignoringAndClosing
    case processing
}

final class HTTPHandler: ChannelInboundHandler, RemovableChannelHandler {
    typealias InboundIn = HTTPServerRequestPart
    typealias OutboundOut = HTTPServerResponsePart

    static let handlerName = "yap.http"

    private let models: YapModels
    private let sessionLimiter: SessionLimiter
    private let maxUploadBytes: Int
    private let transcriptionQueue: DispatchQueue
    private let upgradeState: ChannelUpgradeState
    private var state: RequestState = .idle

    init(
        models: YapModels,
        sessionLimiter: SessionLimiter,
        maxUploadBytes: Int,
        transcriptionQueue: DispatchQueue,
        upgradeState: ChannelUpgradeState
    ) {
        self.models = models
        self.sessionLimiter = sessionLimiter
        self.maxUploadBytes = maxUploadBytes
        self.transcriptionQueue = transcriptionQueue
        self.upgradeState = upgradeState
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let part = unwrapInboundIn(data)

        switch part {
        case .head(let head):
            handleHead(head, context: context)
        case .body(let chunk):
            handleBody(chunk, context: context)
        case .end:
            handleEnd(context: context)
        }
    }

    func channelInactive(context: ChannelHandlerContext) {
        state = .ignoringAndClosing
        context.fireChannelInactive()
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        if error is NIOWebSocketUpgradeError {
            return
        }
        state = .ignoringAndClosing
        context.close(promise: nil)
    }

    private func handleHead(_ head: HTTPRequestHead, context: ChannelHandlerContext) {
        switch state {
        case .ignoringAndClosing, .processing:
            return
        case .idle, .ready, .collecting:
            break
        }

        guard let boundPort = context.channel.localAddress?.port,
              SecurityGuard.validateLoopbackRequest(headers: head.headers, boundPort: boundPort)
        else {
            rejectImmediately(status: .forbidden, message: "Forbidden: loopback requests without Origin required", context: context)
            return
        }

        guard let components = URLComponents(string: head.uri) else {
            state = .ready(.json(status: .badRequest, body: Self.encodeError("Invalid request URI"), keepAlive: head.isKeepAlive))
            return
        }

        let keepAlive = head.isKeepAlive
        switch components.path {
        case "/v1/health":
            guard head.method == .GET else {
                state = .ready(.json(
                    status: .methodNotAllowed,
                    body: Self.encodeError("Method not allowed"),
                    keepAlive: keepAlive,
                    allowHeader: "GET"
                ))
                return
            }
            let payload = HealthResponse(
                status: "ok",
                modelLoaded: true,
                languages: models.supportedLanguages,
                tinyasrVersion: models.tinyasrVersion
            )
            state = .ready(.json(status: .ok, body: Self.encodeJSON(payload), keepAlive: keepAlive))

        case "/v1/models":
            guard head.method == .GET else {
                state = .ready(.json(
                    status: .methodNotAllowed,
                    body: Self.encodeError("Method not allowed"),
                    keepAlive: keepAlive,
                    allowHeader: "GET"
                ))
                return
            }
            let payload = ModelsResponse(
                languages: models.supportedLanguages,
                chunkMs: models.chunkMilliseconds,
                hasParagraphModel: models.hasParagraphModel,
                tinyasrVersion: models.tinyasrVersion
            )
            state = .ready(.json(status: .ok, body: Self.encodeJSON(payload), keepAlive: keepAlive))

        case "/v1/transcribe":
            guard head.method == .POST else {
                state = .ready(.json(
                    status: .methodNotAllowed,
                    body: Self.encodeError("Method not allowed"),
                    keepAlive: keepAlive,
                    allowHeader: "POST"
                ))
                return
            }
            prepareTranscribe(head: head, queryItems: components.queryItems ?? [], keepAlive: keepAlive, context: context)

        case "/v1/stream":
            if let rejection = upgradeState.takeRejection() {
                let allowHeader: String? = rejection.status == .methodNotAllowed ? "GET" : nil
                rejectImmediately(
                    status: rejection.status,
                    message: rejection.message,
                    allowHeader: allowHeader,
                    context: context
                )
                return
            }
            guard head.method == .GET else {
                rejectImmediately(
                    status: .methodNotAllowed,
                    message: "Method not allowed",
                    allowHeader: "GET",
                    context: context
                )
                return
            }
            switch StreamConfig.parse(models: models, queryItems: components.queryItems ?? []) {
            case .success:
                rejectImmediately(
                    status: .badRequest,
                    message: "Expected valid WebSocket upgrade request",
                    context: context
                )
            case .failure(let error):
                rejectImmediately(
                    status: error.status,
                    message: error.message,
                    context: context
                )
            }

        default:
            state = .ready(.json(status: .notFound, body: Self.encodeError("Not found"), keepAlive: keepAlive))
        }
    }

    private func prepareTranscribe(
        head: HTTPRequestHead,
        queryItems: [URLQueryItem],
        keepAlive: Bool,
        context: ChannelHandlerContext
    ) {
        let contentLengths = head.headers["Content-Length"]
        if contentLengths.count > 1 {
            rejectImmediately(status: .badRequest, message: "Multiple Content-Length headers are not allowed", context: context)
            return
        }
        var initialCapacity = 0
        if let rawLength = contentLengths.first {
            guard let length = Int(rawLength.trimmingCharacters(in: .whitespaces)), length >= 0 else {
                rejectImmediately(status: .badRequest, message: "Invalid Content-Length header", context: context)
                return
            }
            if length > maxUploadBytes {
                rejectImmediately(
                    status: .payloadTooLarge,
                    message: "Request body exceeds maximum upload size of \(maxUploadBytes) bytes",
                    context: context
                )
                return
            }
            initialCapacity = min(length, 64 * 1024)
        }

        switch parseTranscribeRequest(headers: head.headers, queryItems: queryItems, keepAlive: keepAlive) {
        case .success(let request):
            let buffer = context.channel.allocator.buffer(capacity: initialCapacity)
            state = .collecting(request, buffer)
        case .failure(let error):
            state = .ready(.json(status: error.status, body: Self.encodeError(error.message), keepAlive: keepAlive))
        }
    }

    private func parseTranscribeRequest(
        headers: HTTPHeaders,
        queryItems: [URLQueryItem],
        keepAlive: Bool
    ) -> Result<TranscribeRequest, RequestValidationError> {
        let streamConfig: StreamConfig
        switch StreamConfig.parse(models: models, queryItems: queryItems) {
        case .success(let parsed):
            streamConfig = parsed
        case .failure(let error):
            return .failure(error)
        }

        let contentTypes = headers["Content-Type"]
        guard contentTypes.count == 1 else {
            return .failure(RequestValidationError(
                status: .badRequest,
                message: "Content-Type header must be audio/wav or application/octet-stream"
            ))
        }
        let mediaType = contentTypes[0]
            .split(separator: ";", maxSplits: 1)
            .first
            .map { $0.trimmingCharacters(in: .whitespaces).lowercased() } ?? ""

        let inputKind: AudioInputKind
        switch mediaType {
        case "audio/wav":
            inputKind = .wav
        case "application/octet-stream":
            inputKind = .rawPCM(streamConfig.format)
        default:
            return .failure(RequestValidationError(
                status: .badRequest,
                message: "Unsupported Content-Type '\(mediaType)'"
            ))
        }

        let contextTitle = Self.nonEmptyQueryValue(named: "context_title", in: queryItems)
        let contextDescription = Self.nonEmptyQueryValue(named: "context_description", in: queryItems)
        let contextBias: ContextBias? = (contextTitle != nil || contextDescription != nil)
            ? ContextBias(title: contextTitle, description: contextDescription)
            : nil

        return .success(TranscribeRequest(
            language: streamConfig.language,
            beam: streamConfig.beam,
            inputKind: inputKind,
            context: contextBias,
            keepAlive: keepAlive
        ))
    }

    private func handleBody(_ chunk: ByteBuffer, context: ChannelHandlerContext) {
        switch state {
        case .collecting(let request, var buffer):
            guard chunk.readableBytes <= maxUploadBytes - buffer.readableBytes else {
                rejectImmediately(
                    status: .payloadTooLarge,
                    message: "Request body exceeds maximum upload size of \(maxUploadBytes) bytes",
                    context: context
                )
                return
            }
            state = .idle
            var incoming = chunk
            buffer.writeBuffer(&incoming)
            state = .collecting(request, buffer)
        case .idle, .ready, .ignoringAndClosing, .processing:
            break
        }
    }

    private func handleEnd(context: ChannelHandlerContext) {
        let currentState = state
        switch currentState {
        case .idle, .ignoringAndClosing, .processing:
            return

        case .ready(let action):
            state = .idle
            switch action {
            case .json(let status, let body, let keepAlive, let allowHeader):
                Self.writeJSONResponse(
                    channel: context.channel,
                    status: status,
                    body: body,
                    keepAlive: keepAlive,
                    allowHeader: allowHeader
                )
            }

        case .collecting(let request, var buffer):
            let bodyData = buffer.readData(length: buffer.readableBytes) ?? Data()
            guard !bodyData.isEmpty else {
                state = .idle
                Self.writeJSONResponse(
                    channel: context.channel,
                    status: .badRequest,
                    body: Self.encodeError("Request body is empty"),
                    keepAlive: request.keepAlive
                )
                return
            }

            guard sessionLimiter.tryAcquire() else {
                state = .idle
                Self.writeJSONResponse(
                    channel: context.channel,
                    status: .tooManyRequests,
                    body: Self.encodeError("Too many concurrent transcription requests"),
                    keepAlive: request.keepAlive
                )
                return
            }

            state = .processing
            let models = self.models
            let sessionLimiter = self.sessionLimiter
            let channel = context.channel
            let loopBoundHandler = NIOLoopBound(self, eventLoop: context.eventLoop)

            transcriptionQueue.async {
                defer { sessionLimiter.release() }
                let outcome = Self.runTranscription(models: models, request: request, bodyData: bodyData)
                channel.eventLoop.execute {
                    let handler = loopBoundHandler.value
                    guard channel.isActive else { return }
                    handler.state = .idle
                    Self.writeJSONResponse(
                        channel: channel,
                        status: outcome.status,
                        body: outcome.body,
                        keepAlive: request.keepAlive
                    )
                }
            }
        }
    }

    private func rejectImmediately(
        status: HTTPResponseStatus,
        message: String,
        allowHeader: String? = nil,
        context: ChannelHandlerContext
    ) {
        state = .ignoringAndClosing
        Self.writeJSONResponse(
            channel: context.channel,
            status: status,
            body: Self.encodeError(message),
            keepAlive: false,
            allowHeader: allowHeader,
            closeAfterWrite: true
        )
    }

    private static func runTranscription(
        models: YapModels,
        request: TranscribeRequest,
        bodyData: Data
    ) -> (status: HTTPResponseStatus, body: Data) {
        do {
            let pcm: [Float]
            switch request.inputKind {
            case .wav:
                pcm = try AudioConverter.decodeWAVTo16kMonoFloat(bodyData)
            case .rawPCM(let format):
                pcm = try AudioConverter.decodeRawPCM(bodyData, format: format)
            }
            let transcriber = try YapFileTranscriber(
                models: models,
                language: request.language,
                beam: request.beam,
                context: request.context
            )
            let result = try transcriber.transcribe(pcm16kMono: pcm)
            return (.ok, encodeJSON(result))
        } catch let error as YapEngineError {
            switch error {
            case .invalidAudioFormat, .unsupportedLanguage:
                return (.badRequest, encodeError(error.localizedDescription))
            case .transcriptionFailed, .modelLoadFailed, .modelsNotFound, .downloadFailed, .decompressionFailed:
                return (.internalServerError, encodeError(error.localizedDescription))
            }
        } catch {
            return (.internalServerError, encodeError(error.localizedDescription))
        }
    }

    private static func nonEmptyQueryValue(named name: String, in queryItems: [URLQueryItem]) -> String? {
        guard let value = queryItems.first(where: { $0.name == name })?.value,
              !value.isEmpty
        else {
            return nil
        }
        return value
    }

    static func encodeError(_ message: String) -> Data {
        encodeJSON(ErrorResponse(error: message))
    }

    static func encodeJSON<T: Encodable>(_ value: T) -> Data {
        (try? JSONEncoder().encode(value)) ?? Data("{\"error\":\"Failed to encode JSON response\"}".utf8)
    }

    static func writeJSONResponse(
        channel: Channel,
        status: HTTPResponseStatus,
        body: Data,
        keepAlive: Bool,
        allowHeader: String? = nil,
        closeAfterWrite: Bool = false
    ) {
        var headers = HTTPHeaders()
        headers.add(name: "Content-Type", value: "application/json")
        headers.add(name: "Content-Length", value: "\(body.count)")
        if let allowHeader {
            headers.add(name: "Allow", value: allowHeader)
        }
        let shouldClose = closeAfterWrite || !keepAlive
        headers.add(name: "Connection", value: shouldClose ? "close" : "keep-alive")

        var buffer = channel.allocator.buffer(capacity: body.count)
        buffer.writeBytes(body)

        let head = HTTPResponseHead(version: .http1_1, status: status, headers: headers)
        channel.write(HTTPServerResponsePart.head(head), promise: nil)
        channel.write(HTTPServerResponsePart.body(.byteBuffer(buffer)), promise: nil)
        let endFuture = channel.writeAndFlush(HTTPServerResponsePart.end(nil))
        if shouldClose {
            let mode: CloseMode = closeAfterWrite ? .output : .all
            endFuture.whenComplete { _ in
                channel.close(mode: mode, promise: nil)
            }
        }
    }
}
