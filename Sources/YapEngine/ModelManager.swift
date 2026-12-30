import Foundation

public struct ModelPaths: Equatable, Sendable {
    public let asrURL: URL
    public let vadURL: URL
    public let paraURL: URL?

    public init(asrURL: URL, vadURL: URL, paraURL: URL? = nil) {
        self.asrURL = asrURL
        self.vadURL = vadURL
        self.paraURL = paraURL
    }
}

public struct ModelManager: Sendable {
    public static let defaultPackFile = "en-es-it-pt.tzf"
    public static let vadFile = "silero_vad.onnx"
    private static let paraFile = "tinypar.tpar"
    private static let pinnedBaseURL = "https://raw.githubusercontent.com/dkaraush/tinyasr/c2e03f26442ab2e4b9e14c3919a85eede2f86d84/models"
    public static let defaultPackURL = URL(string: "\(pinnedBaseURL)/\(defaultPackFile).gz")!
    public static let defaultVADURL = URL(string: "\(pinnedBaseURL)/\(vadFile).gz")!

    public static var defaultCacheDirectory: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport
            .appendingPathComponent("yap", isDirectory: true)
            .appendingPathComponent("models", isDirectory: true)
    }

    public init() {}

    public func resolveModels(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        bundleResourceURL: URL? = Bundle.main.resourceURL,
        cacheDirectory: URL = ModelManager.defaultCacheDirectory
    ) throws -> ModelPaths {
        var candidates = [URL]()

        if let envDir = environment["YAP_MODELS_DIR"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !envDir.isEmpty {
            candidates.append(URL(fileURLWithPath: envDir, isDirectory: true))
        }
        if let bundleResourceURL {
            candidates.append(bundleResourceURL.appendingPathComponent("models", isDirectory: true))
        }
        candidates.append(cacheDirectory)

        for directory in candidates {
            let asrURL = directory.appendingPathComponent(Self.defaultPackFile)
            let vadURL = directory.appendingPathComponent(Self.vadFile)
            if Self.regularFileExists(at: asrURL) && Self.regularFileExists(at: vadURL) {
                let paraCandidate = directory.appendingPathComponent(Self.paraFile)
                let paraURL = Self.regularFileExists(at: paraCandidate) ? paraCandidate : nil
                return ModelPaths(asrURL: asrURL, vadURL: vadURL, paraURL: paraURL)
            }
        }

        throw YapEngineError.modelsNotFound(searchedPaths: candidates.map(\.path))
    }

    public func downloadDefaultModels(
        to directory: URL = ModelManager.defaultCacheDirectory,
        session: URLSession = .shared,
        validator: ((ModelPaths) throws -> Void)? = nil
    ) async throws -> ModelPaths {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)

        let asrGzipURL = try await Self.downloadFile(from: Self.defaultPackURL, session: session)
        defer { try? fm.removeItem(at: asrGzipURL) }

        let vadGzipURL = try await Self.downloadFile(from: Self.defaultVADURL, session: session)
        defer { try? fm.removeItem(at: vadGzipURL) }

        return try decompressAndInstall(
            asrGzipURL: asrGzipURL,
            vadGzipURL: vadGzipURL,
            to: directory,
            validator: validator
        )
    }

    public func decompressAndInstall(
        asrGzipURL: URL,
        vadGzipURL: URL,
        to directory: URL,
        validator: ((ModelPaths) throws -> Void)? = nil
    ) throws -> ModelPaths {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)

        let stagingDir = directory.appendingPathComponent(".staging-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: stagingDir) }

        let tmpASR = stagingDir.appendingPathComponent(Self.defaultPackFile)
        let tmpVAD = stagingDir.appendingPathComponent(Self.vadFile)

        try Self.gunzip(source: asrGzipURL, destination: tmpASR)
        try Self.gunzip(source: vadGzipURL, destination: tmpVAD)

        let tmpPaths = ModelPaths(asrURL: tmpASR, vadURL: tmpVAD, paraURL: nil)
        try validator?(tmpPaths)

        let destASR = directory.appendingPathComponent(Self.defaultPackFile)
        let destVAD = directory.appendingPathComponent(Self.vadFile)
        try Self.replaceAtomically(destination: destASR, with: tmpASR)
        try Self.replaceAtomically(destination: destVAD, with: tmpVAD)

        let paraCandidate = directory.appendingPathComponent(Self.paraFile)
        let paraURL = Self.regularFileExists(at: paraCandidate) ? paraCandidate : nil
        return ModelPaths(asrURL: destASR, vadURL: destVAD, paraURL: paraURL)
    }

    private static func downloadFile(from url: URL, session: URLSession) async throws -> URL {
        let (tempURL, response) = try await session.download(from: url)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            try? FileManager.default.removeItem(at: tempURL)
            throw YapEngineError.downloadFailed("HTTP \(http.statusCode) downloading \(url.lastPathComponent)")
        }
        return tempURL
    }

    private static func gunzip(source: URL, destination: URL) throws {
        guard FileManager.default.createFile(atPath: destination.path, contents: nil) else {
            throw YapEngineError.decompressionFailed("Could not create temporary file at \(destination.path)")
        }
        let outputHandle = try FileHandle(forWritingTo: destination)
        defer { try? outputHandle.close() }

        let stderrPipe = Pipe()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/gunzip")
        process.arguments = ["-c", source.path]
        process.standardOutput = outputHandle
        process.standardError = stderrPipe

        do {
            try process.run()
        } catch {
            throw YapEngineError.decompressionFailed("Failed launching gunzip: \(error.localizedDescription)")
        }
        let errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        guard process.terminationStatus == 0 else {
            let errText = String(decoding: errData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw YapEngineError.decompressionFailed(
                errText.isEmpty ? "gunzip exited with status \(process.terminationStatus)" : errText
            )
        }
    }

    private static func replaceAtomically(destination: URL, with source: URL) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: destination.path) {
            _ = try fm.replaceItemAt(destination, withItemAt: source)
        } else {
            try fm.moveItem(at: source, to: destination)
        }
    }

    private static func regularFileExists(at url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && !isDirectory.boolValue
    }
}
