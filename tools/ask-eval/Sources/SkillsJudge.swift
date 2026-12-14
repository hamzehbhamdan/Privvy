import Foundation
import FoundationModels

/// Apple Intelligence reading a code-written answer against the question: does it give what was asked? A reading
/// task with three fixed choices; it never writes or changes the answer. Written once and run once on each set, not
/// tuned: `ask-eval judge IN OUT` adds `judge` to every answer of an `ask-eval skills` file.
enum SkillsJudge {
    static let choices = ["answers", "partly", "cannotKnow"]
    static let instructions = """
    A person asked a question about their own money, and a money app answered with figures from their accounts. \
    Decide whether the answer gives what the question asks for. \
    answers: it gives what was asked. \
    partly: it gives related figures but not the thing asked (a different period, only one of two things compared, \
    a total when a share or a comparison was asked, a balance when a forecast was asked). \
    cannotKnow: the question asks for something the app's figures can't tell (an opinion, a reason, usage, advice, \
    whether something is enough or good), and the answer doesn't say so.
    """

    static func judge(question: String, answer: String) async -> String {
        do {
            let pick = DynamicGenerationSchema(type: String.self, guides: [.anyOf(choices)])
            let schema = try GenerationSchema(root: DynamicGenerationSchema(name: "Verdict", properties: [
                DynamicGenerationSchema.Property(name: "verdict", description: "answers, partly or cannotKnow", schema: pick, isOptional: false),
            ]), dependencies: [])
            let session = LanguageModelSession(instructions: instructions)
            let r = try await session.respond(to: "Question: \(question)\n\nAnswer: \(answer)", schema: schema,
                                              options: GenerationOptions(temperature: 0))
            return try r.content.value(String.self, forProperty: "verdict")
        } catch {
            return "failed"
        }
    }

    static func run(input: String, output: String) async throws {
        let clock = ContinuousClock(), t0 = clock.now
        var out: [String] = []
        var calls = 0
        for line in try String(contentsOfFile: input, encoding: .utf8).split(separator: "\n") where !line.isEmpty {
            guard var row = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  var answers = row["answers"] as? [String: [String: Any]], let question = row["question"] as? String else { continue }
            for (k, var a) in answers {
                a["judge"] = await judge(question: question, answer: a["text"] as? String ?? "")
                answers[k] = a
                calls += 1
            }
            row["answers"] = answers
            out.append(String(decoding: try JSONSerialization.data(withJSONObject: row, options: [.sortedKeys, .withoutEscapingSlashes]), as: UTF8.self))
            print("\(row["id"] ?? "") " + answers.map { "\($0.key)=\($0.value["judge"] ?? "")" }.sorted().joined(separator: " "))
            fflush(stdout)
        }
        try (out.joined(separator: "\n") + "\n").write(toFile: output, atomically: true, encoding: .utf8)
        print(String(format: "Judged %d answers in %.0f s.", calls, (clock.now - t0).seconds))
    }
}
