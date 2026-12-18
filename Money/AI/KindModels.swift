import CoreML
import CryptoKit
import Foundation
import MoneyCore

/// Typed Ask's type classifier, loaded from a folder of swappable files: `manifest.json` (MoneyCore's
/// `KindModelManifest`: which files, how each reads the question, how they combine, the cutoff) and the model files it
/// names. The app bundles one folder (`TypedAskModel`, built by tools/kind-classifier). A `TypedAskModel` folder in
/// Application Support with its own manifest wins, so a later model replaces the files without a code change.
///
/// Create ML files (`.mlmodel`) are compiled on the device the first time and kept in Caches by their sha256. Nothing
/// is downloaded here: the meaning head and BERT use the OS's embedding assets and are left out when they aren't there;
/// `LanguageAsset` offers the person Apple's download, then calls `reload()`. The Ask eval harness loads its folder through `load(folder:)` and asks through `typedAsk`, so its type
/// decisions are the app's.
actor KindModels {
    static let shared = KindModels()

    /// The loaded parts of one folder's setup.
    struct Setup: Sendable {
        let manifest: KindModelManifest
        let folder: URL
        /// Each part's model, in the manifest's order; nil for one that couldn't load (left out of the average).
        let parts: [(any KindClassifier)?]

        /// How many parts loaded (all of them, normally).
        var loadedParts: Int { parts.compactMap { $0 }.count }

        /// The classifier for one person's data: their stores, bills and accounts become placeholders.
        func classifier(_ ins: Insights) -> (any KindClassifier)? {
            manifest.classifier(parts, placeholders: KindPlaceholders(insights: ins))
        }
    }

    private var cached: Setup??
    /// Bumped by `reload()`: a load that began before it isn't kept, since it may have run without the parts the
    /// new language file brings (the actor can run `reload()` while `current()` waits on a load).
    private var generation = 0

    /// The setup the app asks with (loaded once), or nil when no folder has a manifest whose parts load.
    func current() async -> Setup? {
        if let cached { return cached }
        let started = generation
        var setup: Setup?
        for folder in [Self.overrideFolder, Self.bundledFolder].compactMap({ $0 }) {
            if let s = await Self.load(folder: folder) { setup = s; break }
        }
        if generation == started { cached = .some(setup) }
        return setup
    }

    /// Drops the loaded setup, so the next question loads the folder again: after Apple's language file arrives
    /// (`LanguageAsset`), the parts that read with it can run.
    func reload() {
        cached = nil
        generation += 1
    }

    /// The bundled folder.
    static var bundledFolder: URL? { Bundle.main.url(forResource: "TypedAskModel", withExtension: nil) }

    /// A later model put in Application Support (it wins when its manifest is there).
    static var overrideFolder: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("TypedAskModel", isDirectory: true)
    }

    /// One folder's setup: its manifest and every part that loads. Nil when there's no manifest or no part loads.
    static func load(folder: URL) async -> Setup? {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("manifest.json")),
              let manifest = try? JSONDecoder().decode(KindModelManifest.self, from: data) else { return nil }
        var parts: [(any KindClassifier)?] = []
        for part in manifest.parts { parts.append(await loadPart(part, in: folder)) }
        guard parts.contains(where: { $0 != nil }) else { return nil }
        return Setup(manifest: manifest, folder: folder, parts: parts)
    }

    private static func loadPart(_ part: KindModelManifest.Part, in folder: URL) async -> (any KindClassifier)? {
        let url = folder.appendingPathComponent(part.file)
        let isDirectory = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
        var sha: String?
        if !isDirectory {
            guard let bytes = try? Data(contentsOf: url) else { return nil }
            sha = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
            if let want = part.sha256, want != sha { return nil }
        }
        switch url.pathExtension {
        case "json":
            return ContextualKindHead(weightsAt: url)
        case "mlmodelc":
            return NLKindClassifier(compiledAt: url, count: 40)
        case "mlmodel":
            guard let compiled = await compiled(url, sha: sha ?? part.file) else { return nil }
            return NLKindClassifier(compiledAt: compiled, count: 40)
        default:
            return nil
        }
    }

    /// A Create ML file compiled once and kept in Caches by its sha256 (a new file gets a new compile).
    private static func compiled(_ url: URL, sha: String) async -> URL? {
        let fm = FileManager.default
        guard let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        let dir = caches.appendingPathComponent("TypedAskModel", isDirectory: true)
        let kept = dir.appendingPathComponent("\(sha).mlmodelc", isDirectory: true)
        if fm.fileExists(atPath: kept.path) { return kept }
        guard let temp = try? await MLModel.compileModel(at: url) else { return nil }
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            try fm.moveItem(at: temp, to: kept)
            return kept
        } catch {
            // Another caller kept it first, or Caches can't be written: use the compiled copy where it is.
            return fm.fileExists(atPath: kept.path) ? kept : temp
        }
    }

    /// Typed Ask over `qs` with this setup: the classifier picks the type, and the manifest's mode decides when to
    /// show: Apple (`model`) checks in the manifest's layered bands, or rescues below the cutoff, when the manifest
    /// says so and `apple` allows; otherwise the cutoff alone decides (the higher one, scaled in, for a question a
    /// part gave no guess for). The manifest's gate, when on, hides an answer that ignores a named store or category
    /// before Apple is asked. Without a setup it's today's Apple typed Ask. `apple` has no default: every caller says
    /// whether Apple Intelligence is here (`AIAvailability.isAvailable`), because layered checks that can't run would
    /// show every answer in the sure band unchecked instead of falling back to the cutoff.
    static func typedAsk(_ setup: Setup?, _ qs: Questions, model: any QuestionModel, apple: Bool) -> TypedAsk {
        guard let setup, let classifier = setup.classifier(qs.data.insights) else { return TypedAsk(questions: qs, model: model) }
        return TypedAsk(questions: qs, model: model, classifier: classifier, mode: setup.manifest.mode(apple: apple),
                        gate: setup.manifest.gates)
    }
}
