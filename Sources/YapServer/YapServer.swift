import Dispatch
import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix
import NIOWebSocket
import YapEngine

public enum YapServerError: Error, LocalizedError, Equatable {
    case alreadyRunning
    case missingBoundPort

    public var errorDescription: String? {
        switch self {
        case .alreadyRunning:
            return "YapServer is already running"
        case .missingBoundPort:
            return "YapServer failed to determine its bound TCP port"
        }
    }
}

public final class YapServer: @unchecked Sendable {
    private struct RunningState {
        let group: MultiThreadedEventLoopGroup
        let channel: Channel
        let boundPort: Int
    }

    private let models: YapModels
    private let requestedPort: Int
    private let maxUploadBytes: Int
    let sessionLimiter: SessionLimiter
    private let transcriptionQueue = DispatchQueue(
        label: "yap.server.transcribe",
        qos: .userInitiated,
        attributes: .concurrent
    )

    private let stateLock = NSLock()
    private var runningState: RunningState?
    private var isStarting = false

    public init(
        models: YapModels,
        port: Int = 18456,
        maxConcurrentSessions: Int = 4,
        maxUploadBytes: Int = 50 * 1024 * 1024
    ) {
        self.models = models
        self.requestedPort = port
        self.sessionLimiter = SessionLimiter(maxConcurrent: maxConcurrentSessions)
        self.maxUploadBytes = maxUploadBytes
    }

    public var isRunning: Bool {
        stateLock.withLock { runningState != nil }
    }

    public var boundPort: Int? {
        stateLock.withLock { runningState?.boundPort }
    }

    public func start() async throws -> Int {
        try stateLock.withLock {
            if runningState != nil || isStarting {
                throw YapServerError.alreadyRunning
            }
            isStarting = true
        }

        let group = MultiThreadedEventLoopGroup(numberOfThreads: max(1, min(System.coreCount, 4)))
        let bootstrap = ServerBootstrap(group: group)
            .serverChannelOption(.backlog, value: 64)
            .serverChannelOption(.socketOption(.so_reuseaddr), value: 1)
            .childChannelOption(.socketOption(.so_reuseaddr), value: 1)
            .childChannelInitializer { [models, sessionLimiter, maxUploadBytes, transcriptionQueue] channel in
                Self.configureChildPipeline(
                    channel: channel,
                    models: models,
                    sessionLimiter: sessionLimiter,
                    maxUploadBytes: maxUploadBytes,
                    transcriptionQueue: transcriptionQueue
                )
            }

        var boundChannel: Channel?
        do {
            let channel = try await bootstrap.bind(host: "127.0.0.1", port: requestedPort).get()
            boundChannel = channel
            guard let actualPort = channel.localAddress?.port else {
                throw YapServerError.missingBoundPort
            }

            stateLock.withLock {
                runningState = RunningState(group: group, channel: channel, boundPort: actualPort)
                isStarting = false
            }
            return actualPort
        } catch {
            if let boundChannel {
                try? await boundChannel.close().get()
            }
            try? await group.shutdownGracefully()
            stateLock.withLock {
                isStarting = false
            }
            throw error
        }
    }

    public func stop() async {
        let state = stateLock.withLock {
            let current = runningState
            runningState = nil
            return current
        }

        guard let state else { return }
        try? await state.channel.close().get()
        try? await state.channel.closeFuture.get()
        try? await state.group.shutdownGracefully()
    }

    private static func configureChildPipeline(
        channel: Channel,
        models: YapModels,
        sessionLimiter: SessionLimiter,
        maxUploadBytes: Int,
        transcriptionQueue: DispatchQueue
    ) -> EventLoopFuture<Void> {
        let upgradeState = ChannelUpgradeState()
        channel.closeFuture.whenComplete { _ in
            upgradeState.releaseAcceptedIfUnused()
        }

        let upgrader = NIOWebSocketServerUpgrader(
            maxFrameSize: WebSocketHandler.maxFrameBytes,
            shouldUpgrade: { channel, head in
                WebSocketHandler.shouldUpgrade(
                    channel: channel,
                    head: head,
                    models: models,
                    sessionLimiter: sessionLimiter,
                    upgradeState: upgradeState
                )
            },
            upgradePipelineHandler: { channel, _ in
                WebSocketHandler.upgradePipeline(
                    channel: channel,
                    models: models,
                    upgradeState: upgradeState
                )
            }
        )

        return channel.pipeline.configureHTTPServerPipeline(
            withPipeliningAssistance: true,
            withServerUpgrade: (
                upgraders: [upgrader],
                completionHandler: { _ in }
            ),
            withErrorHandling: true
        ).flatMapThrowing {
            try channel.pipeline.syncOperations.addHandler(
                HTTPHandler(
                    models: models,
                    sessionLimiter: sessionLimiter,
                    maxUploadBytes: maxUploadBytes,
                    transcriptionQueue: transcriptionQueue,
                    upgradeState: upgradeState
                ),
                name: HTTPHandler.handlerName
            )
        }
    }
}
