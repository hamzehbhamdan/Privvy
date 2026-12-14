import Foundation
import FoundationModels

/// Trying wordings of the narrow Ask's confirmation on answers already graded (from `narrow --out`): how often each
/// says yes to a right answer and to a wrong one. Tuning only; run on question sets already seen.
enum NarrowConfirm {
    struct Variant {
        let name: String
        let instructions: String
        /// Properties before the verdict, which the model writes first.
        let before: [(String, String)]
        let options: [String]
        let yes: Set<String>
        let useAnswer: Bool
    }

    static let lenient = """
    A person asked a money app a question. Decide whether the app's answer, described below, gives the person what \
    they asked for. Say yes if it's about the same thing and gives the figure or list they want, even if it shows more \
    than that or words it differently. Say no if it's about something else, a different period or a different account, \
    category or store, or if the question wants something the answer doesn't have: advice, an opinion, a reason why, \
    a forecast, or a different calculation.
    """

    static let variants: [Variant] = [
        Variant(name: "A current", instructions: Narrow.confirmInstructions, before: [], options: ["yes", "partly", "no"], yes: ["yes"], useAnswer: false),
        Variant(name: "B lenient yes/no", instructions: lenient, before: [], options: ["yes", "no"], yes: ["yes"], useAnswer: false),
        Variant(name: "C lenient, asks first", instructions: lenient,
                before: [("asks", "In a few words, what figure or list the question asks for"), ("shows", "In a few words, what the app's answer gives")],
                options: ["yes", "no"], yes: ["yes"], useAnswer: false),
        Variant(name: "D lenient, answer text", instructions: lenient, before: [], options: ["yes", "no"], yes: ["yes"], useAnswer: true),
        Variant(name: "E lenient, asks first, answer text", instructions: lenient,
                before: [("asks", "In a few words, what figure or list the question asks for"), ("shows", "In a few words, what the app's answer gives")],
                options: ["yes", "no"], yes: ["yes"], useAnswer: true),
    ]

    static func ask(_ v: Variant, question: String, shows: String) async -> String {
        do {
            var props = v.before.map { DynamicGenerationSchema.Property(name: $0.0, description: $0.1, schema: DynamicGenerationSchema(type: String.self), isOptional: false) }
            props.append(.init(name: "verdict", description: v.options.joined(separator: " or "),
                               schema: DynamicGenerationSchema(type: String.self, guides: [.anyOf(v.options)]), isOptional: false))
            let schema = try GenerationSchema(root: DynamicGenerationSchema(name: "Check", properties: props), dependencies: [])
            let session = LanguageModelSession(instructions: v.instructions)
            let r = try await session.respond(to: "Question: \(question)\n\nThe app's answer \(v.useAnswer ? "says" : "shows"): \(shows)",
                                              schema: schema, options: GenerationOptions(temperature: 0))
            return try r.content.value(String.self, forProperty: "verdict")
        } catch {
            FileHandle.standardError.write(Data("confirm failed: \(error)\n".utf8))
            return "failed"
        }
    }

    /// The lenient check as plain text under Apple's permissive filter, for when the guided check is stopped by the
    /// safety filter. Yes only when the reply starts with yes.
    static func plain(question: String, shows: String) async -> String {
        do {
            let model = SystemLanguageModel(guardrails: .permissiveContentTransformations)
            let session = LanguageModelSession(model: model, instructions: lenient + " Reply with one word: yes or no.")
            let r = try await session.respond(to: "Question: \(question)\n\nThe app's answer shows: \(shows)",
                                              options: GenerationOptions(temperature: 0))
            let word = r.content.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
            return word.hasPrefix("yes") ? "yes" : word.hasPrefix("no") ? "no" : "failed"
        } catch {
            FileHandle.standardError.write(Data("plain confirm failed: \(error)\n".utf8))
            return "failed"
        }
    }

    static func run(file: String, only: [String]?) async throws {
        var rows: [(q: String, shows: String, answer: String, right: Bool)] = []
        for line in try String(contentsOfFile: file, encoding: .utf8).split(separator: "\n") where !line.isEmpty {
            let o = try JSONDecoder().decode(NarrowEval.Line.self, from: Data(line.utf8))
            guard let i = o.interpretation, let a = o.answer, let r = o.right else { continue }
            rows.append((o.question, i, a, r))
        }
        for v in variants where only?.contains(where: { v.name.hasPrefix($0) }) ?? true {
            var yesRight = 0, yesWrong = 0
            for row in rows {
                let verdict = await ask(v, question: row.q, shows: v.useAnswer ? row.answer : row.shows)
                if v.yes.contains(verdict) { if row.right { yesRight += 1 } else { yesWrong += 1 } }
            }
            let right = rows.filter(\.right).count, wrong = rows.count - right
            let shown = yesRight + yesWrong
            print("\(v.name): yes to \(yesRight)/\(right) right, \(yesWrong)/\(wrong) wrong; right of shown \(shown == 0 ? "-" : String(format: "%.1f%%", 100.0 * Double(yesRight) / Double(shown)))")
            fflush(stdout)
        }
    }
}
