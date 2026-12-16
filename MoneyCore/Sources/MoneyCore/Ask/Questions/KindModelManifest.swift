import Foundation

/// How typed Ask's type classifier is put together: which model files, how each reads the question, how their
/// confidences combine, and when an answer is shown. It's kept as `manifest.json` beside the model files, so a later
/// model replaces the folder with no code change. tools/kind-classifier writes it with the models; the app
/// (`KindModels`) and the Ask eval harness load the same folder the same way.
public struct KindModelManifest: Codable, Sendable, Equatable {
    /// One model and how it reads the question.
    public struct Part: Codable, Sendable, Equatable {
        /// How the part reads the question.
        public enum Reading: String, Codable, Sendable {
            /// As typed.
            case plain
            /// With `KindPlaceholders` first.
            case words
            /// With `KindPlaceholders`, then as `KindCharGrams` pieces.
            case chars
        }

        /// The file, relative to the manifest's folder: a Create ML text classifier (`.mlmodel`, or compiled
        /// `.mlmodelc`) or a contextual-embedding head (`.json`, read by the app's `ContextualKindHead`).
        public var file: String
        public var reads: Reading
        public var weight: Double
        /// The file's sha256, checked when it loads; a part whose file doesn't match is left out.
        public var sha256: String?

        public init(file: String, reads: Reading, weight: Double = 1, sha256: String? = nil) {
            self.file = file
            self.reads = reads
            self.weight = weight
            self.sha256 = sha256
        }
    }

    /// The setup's name, for the record ("v7").
    public var name: String
    public var parts: [Part]
    /// The parts' confidences averaged (`AveragedClassifier`), or their logs (geometric).
    public var geometric: Bool
    /// An answer is shown when the combined confidence is at least this.
    public var cutoff: Double
    /// The cutoff when a part gives no guess: it couldn't load (the contextual head without the OS's embedding assets,
    /// say), or failed on this question (the embedding can fail when the device is short of memory). Fewer models agree
    /// more easily, so it's higher. Nil: `cutoff` either way.
    public var cutoffWithMissingPart: Double?
    /// Below the cutoff and at or above this, Apple's own pick agreeing with the classifier's also shows the answer
    /// (`TypedMode.classifierRescue`). Nil: Apple is never asked.
    public var appleRescueFloor: Double?

    public init(name: String, parts: [Part], geometric: Bool, cutoff: Double, cutoffWithMissingPart: Double? = nil,
                appleRescueFloor: Double? = nil) {
        self.name = name
        self.parts = parts
        self.geometric = geometric
        self.cutoff = cutoff
        self.cutoffWithMissingPart = cutoffWithMissingPart
        self.appleRescueFloor = appleRescueFloor
    }

    /// The typed Ask mode this setup runs in. `appleRescue` false keeps Apple out even when the manifest has a floor
    /// (a device without Apple Intelligence, or the eval's classifier-only version).
    public func mode(appleRescue: Bool = true) -> TypedMode {
        if appleRescue, let floor = appleRescueFloor { return .classifierRescue(cutoff: cutoff, floor: floor) }
        return .classifierCutoff(cutoff)
    }

    /// The whole classifier from each part's loaded model (in `parts` order; nil for one that couldn't load, which is
    /// left out). Nil when no part loaded. Each part reads the question as `reads` says. For a question a part gives
    /// no guess for, confidences are scaled by `cutoff / cutoffWithMissingPart`, so the mode's one cutoff acts as the
    /// higher one.
    public func classifier(_ loaded: [(any KindClassifier)?], placeholders: KindPlaceholders) -> (any KindClassifier)? {
        var combined: [(any KindClassifier, Double)] = []
        for (part, model) in zip(parts, loaded) {
            guard let model else { continue }
            switch part.reads {
            case .plain: combined.append((model, part.weight))
            case .words: combined.append((PlaceholderClassifier(model, placeholders: placeholders), part.weight))
            case .chars: combined.append((PlaceholderClassifier(CharGramClassifier(model), placeholders: placeholders), part.weight))
            }
        }
        guard !combined.isEmpty else { return nil }
        let average = AveragedClassifier(combined, geometric: geometric)
        guard let higher = cutoffWithMissingPart, higher > cutoff else { return average }
        return MissingPartClassifier(average: average, unloaded: combined.count < parts.count, scale: cutoff / higher)
    }
}

/// A manifest's average that marks a question some part gave no guess for (it didn't load, or failed on that
/// question) by scaling every confidence by `scale`, so the cutoff applied to it acts as the manifest's higher one.
struct MissingPartClassifier: KindClassifier {
    let average: AveragedClassifier
    /// A part didn't load at all.
    let unloaded: Bool
    let scale: Double

    func kinds(of question: String) async -> [KindGuess] {
        let lists = await average.guesses(question)
        let guesses = AveragedClassifier.combine(lists, geometric: average.geometric)
        guard unloaded || lists.contains(where: { $0.0.isEmpty }) else { return guesses }
        return guesses.map { KindGuess(id: $0.id, confidence: $0.confidence * scale) }
    }
}
