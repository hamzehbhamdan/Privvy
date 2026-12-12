import Foundation

/// What happened inside the last question, for the Ask eval (tools/ask-eval). The app never reads it.
public struct AskTrace: Sendable, Equatable {
    public struct Call: Sendable, Equatable {
        public var tool: String
        /// The call's arguments as JSON text.
        public var arguments: String
        /// What the model was told.
        public var detail: String
        /// `result.source?.figures` plus the amounts in `detail`.
        public var figures: [Cents]
        /// The tool refused the call (`AskResult.isError`).
        public var refused: Bool
        /// Set by the call guard.
        public var skipped: Bool = false
        /// Worked out by the app without the model (the plain chart reading, the keyword answer, a file read from the question).
        public var fallback: Bool = false
        /// `AskResult.guess`: the phrase whose places were a guess.
        public var guess: String? = nil

        public init(tool: String, arguments: String, detail: String, figures: [Cents], refused: Bool, skipped: Bool = false,
                    fallback: Bool = false, guess: String? = nil) {
            self.tool = tool; self.arguments = arguments; self.detail = detail
            self.figures = figures; self.refused = refused; self.skipped = skipped
            self.fallback = fallback; self.guess = guess
        }
    }

    /// Why the person's own model's words weren't shown as they were.
    public enum Replacement: String, Sendable, Equatable {
        case madeUpFigure, headlineMissing, noModelAnswer
    }

    public var calls: [Call] = []
    /// The model's words before the check.
    public var modelText: String? = nil
    public var replaced: Replacement? = nil
    /// Times the model was asked.
    public var rounds: Int = 0

    public init() {}
}
