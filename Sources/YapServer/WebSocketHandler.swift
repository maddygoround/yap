import Dispatch
import Foundation
import NIOCore
import NIOFoundationCompat
import NIOHTTP1
import NIOWebSocket
import YapEngine

struct RequestValidationError: Error {
    let status: HTTPResponseStatus
    let message: String
}

struct StreamConfig: Sendable {
    let language: String
    let format: AudioSampleFormat
    let beam: UInt32

    static func parse(
        models: YapModels,
        queryItems: [URLQueryItem]
    ) -> Result<StreamConfig, RequestValidationError> {
        let rawLang: String
        if let langItem = queryItems.first(where: { $0.name == "lang" }) {
            rawLang = langItem.value ?? ""
        } else {
            rawLang = "en"
        }

        let language: String
        do {
            language = try models.validateLanguage(rawLang)
        } catch {
            return .failure(RequestValidationError(status: .badRequest, message: error.localizedDescription))
        }

        let beam: UInt32
        if let beamItem = queryItems.first(where: { $0.name == "beam" }) {
            guard let rawBeam = beamItem.value, let parsed = UInt32(rawBeam), parsed > 0 else {
                return .failure(RequestValidationError(status: .badRequest, message: "Invalid beam parameter"))
            }
            beam = parsed
        } else {
            beam = 4
        }

        let sampleFormat: AudioSampleFormat
        if let formatItem = queryItems.first(where: { $0.name == "format" }) {
            guard let rawFormat = formatItem.value, let parsed = AudioSampleFormat(rawValue: rawFormat) else {
                return .failure(RequestValidationError(status: .badRequest, message: "Unsupported format parameter"))
            }
            sampleFormat = parsed
        } else {
            sampleFormat = .pcmF32LE
        }

        return .success(StreamConfig(language: language, format: sampleFormat, beam: beam))
    }
}

final class SessionLease: @unchecked Sendable {
    private let limiter: SessionLimiter
    private let lock = NSLock()
    private var released = false

    init(limiter: SessionLimiter) {
        self.limiter = limiter
    }

    func release() {
        let shouldRelease = lock.withLock {
            guard !released else { return false }
            released = true
            return true
        }
        if shouldRelease {
            limiter.release()
        }
    }

    deinit {
        release()
    }
}

struct UpgradeRejection: Sendable {
    let status: HTTPResponseStatus
    let message: String
}

final class AcceptedStreamUpgrade: @unchecked Sendable {
    let config: StreamConfig
    let lease: SessionLease

    init(config: StreamConfig, lease: SessionLease) {
        self.config = config
        self.lease = lease
    }
}

final class ChannelUpgradeState: @unchecked Sendable {
    private let lock = NSLock()
    private var accepted: AcceptedStreamUpgrade?
    private var rejection: UpgradeRejection?

    func accept(_ upgrade: AcceptedStreamUpgrade) {
        lock.withLock {
            accepted = upgrade
            rejection = nil
        }
    }

    func takeAccepted() -> AcceptedStreamUpgrade? {
        lock.withLock {
            let current = accepted
            accepted = nil
            return current
        }
    }

    func reject(status: HTTPResponseStatus, message: String) {
        lock.withLock {
            accepted = nil
            rejection = UpgradeRejection(status: status, message: message)
        }
    }

    func takeRejection() -> UpgradeRejection? {
        lock.withLock {
            let current = rejection
            rejection = nil
            return current
        }
    }

    func releaseAcceptedIfUnused() {
        takeAccepted()?.lease.release()
    }
}

private struct ClientControlMessage: Decodable {
    let type: String
    let title: String?
    let description: String?
    let caption: String?
    let score: Float?
}

private struct PartialEventFrame: Encodable {
    let type = "partial"
    let open: [Word]
    let tail: [Word]
    let text: String
}

private struct CommitEventFrame: Encodable {
    let type = "commit"
    let words: [Word]
    let text: String
}

private struct ReplaceEventFrame: Encodable {
    let type = "replace"
    let words: [Word]
    let text: String
}

private struct EOUEventFrame: Encodable {
    let type = "eou"
    let at: Float
    let p: Float
}

private struct DoneEventFrame: Encodable {
    let type = "done"
    let text: String
    let words: [Word]
}

private struct ErrorEventFrame: Encodable {
    let type = "error"
    let message: String
}

private final class SessionCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    func cancel() {
        lock.withLock {
            cancelled = true
        }
    }

    var isCancelled: Bool {
        lock.withLock { cancelled }
    }
}

private final class SessionWorker: @unchecked Sendable {
    private let models: YapModels
    private let config: StreamConfig
    private let cancellation: SessionCancellation
    private let lease: SessionLease
    private var session: YapSession?
    private var builder = TranscriptBuilder()
    private var initFailed = false

    init(models: YapModels, config: StreamConfig, cancellation: SessionCancellation, lease: SessionLease) {
        self.models = models
        self.config = config
        self.cancellation = cancellation
        self.lease = lease
    }

    deinit {
        reset()
    }

    func reset() {
        session = nil
        lease.release()
    }

    func initializeIfNeeded() -> String? {
        guard !cancellation.isCancelled, !initFailed else { return nil }
        if session != nil { return nil }
        do {
            session = try YapSession(
                models: models,
                language: config.language,
                beam: config.beam
            )
            return nil
        } catch {
            initFailed = true
            cancellation.cancel()
            return error.localizedDescription
        }
    }

    func setContext(_ contextBias: ContextBias?) -> String? {
        guard !cancellation.isCancelled else { return nil }
        if let error = initializeIfNeeded() {
            return error
        }
        guard !cancellation.isCancelled, let session else { return nil }
        session.setContext(contextBias)
        return nil
    }

    enum PushResult: Sendable {
        case events([Data])
        case failure(String)
    }

    enum FinishResult: Sendable {
        case completed(events: [Data], done: Data)
        case failure(String)
    }

    func pushAudio(data: Data) -> PushResult {
        guard !cancellation.isCancelled else { return .events([]) }
        if let error = initializeIfNeeded() {
            return .failure(error)
        }
        guard !cancellation.isCancelled, let session else { return .events([]) }

        let pcm: [Float]
        do {
            pcm = try AudioConverter.decodeRawPCM(data, format: config.format)
        } catch {
            cancellation.cancel()
            return .failure(error.localizedDescription)
        }

        guard !cancellation.isCancelled else { return .events([]) }
        let events = session.push(pcm16kMono: pcm)
        guard !cancellation.isCancelled else { return .events([]) }
        return .events(encodeEvents(events))
    }

    func finish() -> FinishResult? {
        guard !cancellation.isCancelled else { return nil }
        if let error = initializeIfNeeded() {
            return .failure(error)
        }
        guard !cancellation.isCancelled, let session else { return nil }

        let events = session.finish()
        guard !cancellation.isCancelled else { return nil }
        let encodedEvents = encodeEvents(events)
        let doneFrame = DoneEventFrame(
            text: builder.committedText,
            words: builder.committedWords
        )
        return .completed(events: encodedEvents, done: WebSocketHandler.encodeJSON(doneFrame))
    }

    private func encodeEvents(_ events: [StreamEvent]) -> [Data] {
        var encoded = [Data]()
        encoded.reserveCapacity(events.count)
        for event in events {
            builder.apply(event)
            switch event {
            case .partial(let open, let tail):
                encoded.append(WebSocketHandler.encodeJSON(
                    PartialEventFrame(open: open, tail: tail, text: builder.liveText)
                ))
            case .commit(let words):
                encoded.append(WebSocketHandler.encodeJSON(
                    CommitEventFrame(words: words, text: builder.committedText)
                ))
            case .replace(let words):
                encoded.append(WebSocketHandler.encodeJSON(
                    ReplaceEventFrame(words: words, text: builder.committedText)
                ))
            case .eou(let at, let probability):
                encoded.append(WebSocketHandler.encodeJSON(
                    EOUEventFrame(at: at, p: probability)
                ))
            }
        }
        return encoded
    }
}

final class WebSocketHandler: ChannelInboundHandler, RemovableChannelHandler {
    typealias InboundIn = WebSocketFrame
    typealias OutboundOut = WebSocketFrame

    static let path = "/v1/stream"
    static let maxFrameBytes = 4 * 1024 * 1024
    static let maxFragmentCount = 4096

    private let cancellation = SessionCancellation()
    private let sessionQueue = DispatchQueue(label: "yap.server.ws-session", qos: .userInitiated)
    private var worker: SessionWorker?
    private var hasRequestedFinish = false
    private var isClosing = false
    private var hasSentClose = false

    init(models: YapModels, config: StreamConfig, lease: SessionLease) {
        self.worker = SessionWorker(models: models, config: config, cancellation: cancellation, lease: lease)
    }

    deinit {
        cancellation.cancel()
    }

    static func shouldUpgrade(
        channel: Channel,
        head: HTTPRequestHead,
        models: YapModels,
        sessionLimiter: SessionLimiter,
        upgradeState: ChannelUpgradeState
    ) -> EventLoopFuture<HTTPHeaders?> {
        guard let components = URLComponents(string: head.uri) else {
            upgradeState.reject(status: .badRequest, message: "Invalid request URI")
            return channel.eventLoop.makeSucceededFuture(nil)
        }

        guard components.path == path else {
            return channel.eventLoop.makeSucceededFuture(nil)
        }

        guard let boundPort = channel.localAddress?.port,
              SecurityGuard.validateLoopbackRequest(headers: head.headers, boundPort: boundPort)
        else {
            upgradeState.reject(
                status: .forbidden,
                message: "Forbidden: loopback requests without Origin required"
            )
            return channel.eventLoop.makeSucceededFuture(nil)
        }

        guard head.method == .GET else {
            upgradeState.reject(status: .methodNotAllowed, message: "Method not allowed")
            return channel.eventLoop.makeSucceededFuture(nil)
        }

        let config: StreamConfig
        switch StreamConfig.parse(models: models, queryItems: components.queryItems ?? []) {
        case .success(let parsed):
            config = parsed
        case .failure(let error):
            upgradeState.reject(status: error.status, message: error.message)
            return channel.eventLoop.makeSucceededFuture(nil)
        }

        guard sessionLimiter.tryAcquire() else {
            upgradeState.reject(
                status: .tooManyRequests,
                message: "Too many concurrent streaming sessions"
            )
            return channel.eventLoop.makeSucceededFuture(nil)
        }

        let lease = SessionLease(limiter: sessionLimiter)
        upgradeState.accept(AcceptedStreamUpgrade(config: config, lease: lease))
        return channel.eventLoop.makeSucceededFuture(HTTPHeaders())
    }

    static func upgradePipeline(
        channel: Channel,
        models: YapModels,
        upgradeState: ChannelUpgradeState
    ) -> EventLoopFuture<Void> {
        guard let accepted = upgradeState.takeAccepted() else {
            return channel.eventLoop.makeFailedFuture(NIOWebSocketUpgradeError.unsupportedWebSocketTarget)
        }

        return channel.pipeline.removeHandler(name: HTTPHandler.handlerName).flatMapError { error in
            if case ChannelPipelineError.notFound = error {
                return channel.eventLoop.makeSucceededFuture(())
            }
            return channel.eventLoop.makeFailedFuture(error)
        }.flatMapThrowing {
            let aggregator = NIOWebSocketFrameAggregator(
                minNonFinalFragmentSize: 0,
                maxAccumulatedFrameCount: maxFragmentCount,
                maxAccumulatedFrameSize: maxFrameBytes
            )
            try channel.pipeline.syncOperations.addHandler(aggregator)
            try channel.pipeline.syncOperations.addHandler(
                WebSocketHandler(
                    models: models,
                    config: accepted.config,
                    lease: accepted.lease
                )
            )
        }.flatMapError { error in
            accepted.lease.release()
            return channel.eventLoop.makeFailedFuture(error)
        }
    }

    func handlerAdded(context: ChannelHandlerContext) {
        guard let worker else { return }
        let channel = context.channel
        let loopBound = NIOLoopBound(self, eventLoop: context.eventLoop)
        sessionQueue.async {
            if let errorMessage = worker.initializeIfNeeded() {
                channel.eventLoop.execute {
                    loopBound.value.sendErrorAndClose(message: errorMessage, channel: channel)
                }
            }
        }
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let frame = unwrapInboundIn(data)

        switch frame.opcode {
        case .binary:
            handleBinary(frame, context: context)
        case .text:
            handleText(frame, context: context)
        case .ping:
            handlePing(frame, context: context)
        case .pong:
            break
        case .connectionClose:
            handleClose(frame, context: context)
        case .continuation:
            sendErrorAndClose(
                message: "Unexpected continuation frame",
                closeCode: .protocolError,
                channel: context.channel
            )
        default:
            break
        }
    }

    func channelInactive(context: ChannelHandlerContext) {
        tearDown()
        context.fireChannelInactive()
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        if error is NIOWebSocketError {
            isClosing = true
            hasSentClose = true
            tearDown()
            return
        }

        if let aggregatorError = error as? NIOWebSocketFrameAggregator.Error {
            let (message, closeCode): (String, WebSocketErrorCode)
            switch aggregatorError {
            case .accumulatedFrameSizeIsTooLarge:
                message = "WebSocket message exceeds maximum size of \(Self.maxFrameBytes) bytes"
                closeCode = .messageTooLarge
            case .tooManyFragments:
                message = "WebSocket message exceeds maximum fragment count of \(Self.maxFragmentCount)"
                closeCode = .messageTooLarge
            case .nonFinalFragmentSizeIsTooSmall:
                message = "WebSocket fragment is too small"
                closeCode = .protocolError
            case .receivedNewFrameWithoutFinishingPrevious:
                message = "Received new WebSocket frame before completing previous fragmented message"
                closeCode = .protocolError
            case .didReceiveFragmentBeforeReceivingTextOrBinaryFrame:
                message = "Received continuation frame without initial text or binary frame"
                closeCode = .protocolError
            }
            sendErrorAndClose(message: message, closeCode: closeCode, channel: context.channel)
            return
        }

        isClosing = true
        tearDown()
        context.close(promise: nil)
    }

    private func handleBinary(_ frame: WebSocketFrame, context: ChannelHandlerContext) {
        guard !isClosing, !hasRequestedFinish, let worker else { return }
        var unmasked = frame.unmaskedData
        guard unmasked.readableBytes > 0,
              let audioData = unmasked.readData(length: unmasked.readableBytes)
        else {
            return
        }

        let channel = context.channel
        let loopBound = NIOLoopBound(self, eventLoop: context.eventLoop)
        sessionQueue.async {
            let result = worker.pushAudio(data: audioData)
            channel.eventLoop.execute {
                let handler = loopBound.value
                guard !handler.isClosing, channel.isActive else { return }
                switch result {
                case .events(let payloads):
                    handler.writeTextFrames(payloads, channel: channel)
                case .failure(let message):
                    handler.sendErrorAndClose(message: message, channel: channel)
                }
            }
        }
    }

    private func handleText(_ frame: WebSocketFrame, context: ChannelHandlerContext) {
        guard !isClosing, !hasRequestedFinish, let worker else { return }
        var unmasked = frame.unmaskedData
        guard let data = unmasked.readData(length: unmasked.readableBytes) else {
            sendErrorAndClose(message: "Failed reading WebSocket text frame", channel: context.channel)
            return
        }

        let message: ClientControlMessage
        do {
            message = try JSONDecoder().decode(ClientControlMessage.self, from: data)
        } catch {
            sendErrorAndClose(
                message: "Invalid JSON control frame: \(error.localizedDescription)",
                channel: context.channel
            )
            return
        }

        let channel = context.channel
        let loopBound = NIOLoopBound(self, eventLoop: context.eventLoop)

        switch message.type {
        case "context":
            let contextBias: ContextBias?
            if message.title != nil || message.description != nil || message.caption != nil {
                contextBias = ContextBias(
                    title: message.title,
                    description: message.description,
                    caption: message.caption,
                    score: message.score ?? 1.0
                )
            } else {
                contextBias = nil
            }
            sessionQueue.async {
                if let errorMessage = worker.setContext(contextBias) {
                    channel.eventLoop.execute {
                        loopBound.value.sendErrorAndClose(message: errorMessage, channel: channel)
                    }
                }
            }

        case "finish":
            hasRequestedFinish = true
            sessionQueue.async {
                guard let result = worker.finish() else { return }
                channel.eventLoop.execute {
                    let handler = loopBound.value
                    guard !handler.isClosing, channel.isActive else { return }
                    switch result {
                    case .completed(let events, let done):
                        handler.writeTextFrames(events, channel: channel, flush: false)
                        handler.sendTerminalTextAndClose(
                            payload: done,
                            closeCode: .normalClosure,
                            channel: channel
                        )
                    case .failure(let message):
                        handler.sendErrorAndClose(message: message, channel: channel)
                    }
                }
            }

        default:
            sendErrorAndClose(
                message: "Unsupported control message type '\(message.type)'",
                channel: channel
            )
        }
    }

    private func handlePing(_ frame: WebSocketFrame, context: ChannelHandlerContext) {
        guard !isClosing else { return }
        let pong = WebSocketFrame(
            fin: true,
            opcode: .pong,
            maskKey: nil,
            data: frame.unmaskedData
        )
        context.writeAndFlush(wrapOutboundOut(pong), promise: nil)
    }

    private func handleClose(_ frame: WebSocketFrame, context: ChannelHandlerContext) {
        let shouldEchoClose = !hasSentClose
        isClosing = true
        tearDown()

        guard shouldEchoClose else {
            context.close(promise: nil)
            return
        }

        hasSentClose = true
        var closeData = frame.unmaskedData
        let replyBuffer: ByteBuffer
        if closeData.readableBytes >= 2, let codeBytes = closeData.readSlice(length: 2) {
            replyBuffer = codeBytes
        } else {
            replyBuffer = context.channel.allocator.buffer(capacity: 0)
        }

        let closeFrame = WebSocketFrame(
            fin: true,
            opcode: .connectionClose,
            maskKey: nil,
            data: replyBuffer
        )
        let channel = context.channel
        context.writeAndFlush(wrapOutboundOut(closeFrame)).whenComplete { _ in
            channel.close(promise: nil)
        }
    }

    private func writeTextFrames(_ payloads: [Data], channel: Channel, flush: Bool = true) {
        guard !payloads.isEmpty else { return }
        for payload in payloads {
            var buffer = channel.allocator.buffer(capacity: payload.count)
            buffer.writeBytes(payload)
            let frame = WebSocketFrame(fin: true, opcode: .text, maskKey: nil, data: buffer)
            channel.write(frame, promise: nil)
        }
        if flush {
            channel.flush()
        }
    }

    private func sendErrorAndClose(
        message: String,
        closeCode: WebSocketErrorCode = .normalClosure,
        channel: Channel
    ) {
        let payload = Self.encodeJSON(ErrorEventFrame(message: message))
        sendTerminalTextAndClose(payload: payload, closeCode: closeCode, channel: channel)
    }

    private func sendTerminalTextAndClose(
        payload: Data,
        closeCode: WebSocketErrorCode,
        channel: Channel
    ) {
        guard !isClosing, channel.isActive else { return }
        isClosing = true
        tearDown()

        var textBuffer = channel.allocator.buffer(capacity: payload.count)
        textBuffer.writeBytes(payload)
        let textFrame = WebSocketFrame(fin: true, opcode: .text, maskKey: nil, data: textBuffer)
        channel.write(textFrame, promise: nil)

        guard !hasSentClose else {
            channel.flush()
            channel.close(promise: nil)
            return
        }

        hasSentClose = true
        var closeBuffer = channel.allocator.buffer(capacity: 2)
        closeBuffer.write(webSocketErrorCode: closeCode)
        let closeFrame = WebSocketFrame(fin: true, opcode: .connectionClose, maskKey: nil, data: closeBuffer)
        channel.writeAndFlush(closeFrame).whenComplete { _ in
            channel.close(promise: nil)
        }
    }

    private func tearDown() {
        cancellation.cancel()
        guard let worker else { return }
        self.worker = nil
        sessionQueue.async {
            worker.reset()
        }
    }

    fileprivate static func encodeJSON<T: Encodable>(_ value: T) -> Data {
        (try? JSONEncoder().encode(value)) ?? Data(#"{"type":"error","message":"Failed to encode JSON event"}"#.utf8)
    }
}
