import Foundation
import Testing
import YapEngine

@Suite
struct ModelManagerTests {
    @Test
    func resolveModelsPrecedenceEnvOverBundleOverCache() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("yap-model-tests-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: root) }

        let envDir = root.appendingPathComponent("env", isDirectory: true)
        let bundleDir = root.appendingPathComponent("bundle", isDirectory: true)
        let bundleModelsDir = bundleDir.appendingPathComponent("models", isDirectory: true)
        let cacheDir = root.appendingPathComponent("cache", isDirectory: true)
        let emptyDir = root.appendingPathComponent("empty", isDirectory: true)

        try fm.createDirectory(at: emptyDir, withIntermediateDirectories: true)

        let manager = ModelManager()

        do {
            _ = try manager.resolveModels(environment: [:], bundleResourceURL: emptyDir, cacheDirectory: emptyDir)
            Issue.record("Expected modelsNotFound when all locations are empty")
        } catch let error as YapEngineError {
            guard case .modelsNotFound = error else {
                Issue.record("Unexpected YapEngineError: \(error)")
                return
            }
        }

        try createDummyModels(in: cacheDir)
        let fromCache = try manager.resolveModels(environment: [:], bundleResourceURL: emptyDir, cacheDirectory: cacheDir)
        #expect(fromCache.asrURL.deletingLastPathComponent().standardizedFileURL == cacheDir.standardizedFileURL)
        #expect(fromCache.vadURL.deletingLastPathComponent().standardizedFileURL == cacheDir.standardizedFileURL)
        #expect(fromCache.paraURL == nil)

        try createDummyModels(in: bundleModelsDir)
        let fromBundle = try manager.resolveModels(environment: [:], bundleResourceURL: bundleDir, cacheDirectory: cacheDir)
        #expect(fromBundle.asrURL.deletingLastPathComponent().standardizedFileURL == bundleModelsDir.standardizedFileURL)

        try createDummyModels(in: envDir)
        let fromEnv = try manager.resolveModels(
            environment: ["YAP_MODELS_DIR": envDir.path],
            bundleResourceURL: bundleDir,
            cacheDirectory: cacheDir
        )
        #expect(fromEnv.asrURL.deletingLastPathComponent().standardizedFileURL == envDir.standardizedFileURL)
    }

    @Test
    func atomicDecompressWritesOnlyOnValidationSuccess() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("yap-decompress-tests-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: root) }
        try fm.createDirectory(at: root, withIntermediateDirectories: true)

        let destDir = root.appendingPathComponent("dest", isDirectory: true)
        let asrSource = root.appendingPathComponent("asr.raw")
        let vadSource = root.appendingPathComponent("vad.raw")
        let asrGZ = root.appendingPathComponent("en-es-it-pt.tzf.gz")
        let vadGZ = root.appendingPathComponent("silero_vad.onnx.gz")

        let expectedASR = Data("new-asr-payload".utf8)
        let expectedVAD = Data("new-vad-payload".utf8)
        try expectedASR.write(to: asrSource)
        try expectedVAD.write(to: vadSource)
        try gzip(source: asrSource, destination: asrGZ)
        try gzip(source: vadSource, destination: vadGZ)

        let existingASR = Data("existing-asr".utf8)
        let existingVAD = Data("existing-vad".utf8)
        try fm.createDirectory(at: destDir, withIntermediateDirectories: true)
        try existingASR.write(to: destDir.appendingPathComponent(ModelManager.defaultPackFile))
        try existingVAD.write(to: destDir.appendingPathComponent(ModelManager.vadFile))

        let manager = ModelManager()

        struct ValidationBoom: Error {}
        do {
            _ = try manager.decompressAndInstall(asrGzipURL: asrGZ, vadGzipURL: vadGZ, to: destDir) { tmpPaths in
                #expect(try Data(contentsOf: tmpPaths.asrURL) == expectedASR)
                #expect(try Data(contentsOf: tmpPaths.vadURL) == expectedVAD)
                throw ValidationBoom()
            }
            Issue.record("Expected validator error to propagate")
        } catch is ValidationBoom {}

        #expect(try Data(contentsOf: destDir.appendingPathComponent(ModelManager.defaultPackFile)) == existingASR)
        #expect(try Data(contentsOf: destDir.appendingPathComponent(ModelManager.vadFile)) == existingVAD)

        var validatorRan = false
        let installed = try manager.decompressAndInstall(asrGzipURL: asrGZ, vadGzipURL: vadGZ, to: destDir) { (tmpPaths: ModelPaths) throws in
            validatorRan = true
            #expect(try Data(contentsOf: tmpPaths.asrURL) == expectedASR)
            #expect(try Data(contentsOf: tmpPaths.vadURL) == expectedVAD)
        }
        #expect(validatorRan)

        #expect(try Data(contentsOf: installed.asrURL) == expectedASR)
        #expect(try Data(contentsOf: installed.vadURL) == expectedVAD)
        let remainingEntries = try fm.contentsOfDirectory(atPath: destDir.path).sorted()
        #expect(remainingEntries == [ModelManager.defaultPackFile, ModelManager.vadFile].sorted())
    }

    private func createDummyModels(in directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("asr".utf8).write(to: directory.appendingPathComponent(ModelManager.defaultPackFile))
        try Data("vad".utf8).write(to: directory.appendingPathComponent(ModelManager.vadFile))
    }

    private func gzip(source: URL, destination: URL) throws {
        FileManager.default.createFile(atPath: destination.path, contents: nil)
        let outputHandle = try FileHandle(forWritingTo: destination)
        defer { try? outputHandle.close() }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/gzip")
        process.arguments = ["-c", source.path]
        process.standardOutput = outputHandle
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
    }
}
