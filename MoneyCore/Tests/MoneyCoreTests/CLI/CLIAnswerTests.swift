// What `finances ask` gets back: who answered, when files are included, and which file names the tool will write.
import Foundation
import Testing
@testable import MoneyCore

@Suite("CLI answer")
struct CLIAnswerTests {
    static let file = CLIExportFile(title: "Dining", filename: "dining.csv", csv: "a,b\r\n1,2\r\n")

    private func make(_ provenance: AskAnswer.Provenance = .appleModel, files: [CLIExportFile] = []) -> CLIAnswer? {
        let answer = AskAnswer(
            text: "You spent $900.00 on Dining in November.\nThat is up.", provenance: provenance,
            sources: [AskSource(icon: "fork.knife", title: "Spending", detail: "November by category", value: "$900.00"),
                      AskSource(icon: "target", title: "Budget", detail: "Dining target", value: nil)],
            exports: [AskExport(request: ExportRequest(format: .csv), title: "Dining")],
            followUps: ["What about October?"], note: "One figure is a guess.")
        var out = CLIAnswer(question: "How much on food?", answer: answer, demo: false)
        out?.files = files
        return out
    }

    /// `answeredBy` for each way Ask can answer.
    @Test(arguments: [
        (AskAnswer.Provenance.appleModel, "apple"),
        (.localModel("gemma4:26b"), "ollama:gemma4:26b"),
        (.computed, "computed"),
        (.fallback, "computed"),
        (.smallTalk, "computed"),
        // Finances' help text, shown when nothing could answer, never reads as an answer that was worked out.
        (.unanswered(help: true), "help"),
    ])
    func answeredBy(_ provenance: AskAnswer.Provenance, _ name: String) {
        #expect(make(provenance)?.answeredBy == name)
    }

    /// "Couldn't answer" isn't an answer: the CLI sends it as an error.
    @Test func nothingAnsweredIsNoAnswer() {
        #expect(make(.unanswered(help: false)) == nil)
        #expect(AskAnswer.Provenance.unanswered(help: false).answeredBy == nil)
    }

    @Test func noteIsPassedThroughUnchanged() {
        #expect(make()?.note == "One figure is a guess.")
    }

    @Test func filesEmptyUnlessAsked() throws {
        #expect(try #require(make()).files.isEmpty)
        #expect(make(files: [Self.file])?.files == [Self.file])
    }

    @Test func answerGolden() throws {
        let answer = try #require(make(files: [Self.file]))
        let out = CLIFormat.render(.answer(answer), as: .json, locale: CLIFormatTests.en)
        #expect(out == (try CLIFormatTests.golden("answer")))
    }

    @Test func csvKeepsTextSafeAndGuarded() {
        let table = ExportTable(dataset: .transactions, columns: [.init(title: "Name", width: 10)],
                                rows: [[.text("evil\u{1B}[31m")], [.text("=SUM(A1)")]])
        let csv = CLIAnswer.csv(for: table)
        #expect(!csv.contains("\u{1B}"))
        #expect(csv.contains("evil [31m"))
        #expect(csv.contains("'=SUM(A1)"))
    }

    @Test func saveNameIsSanitised() {
        #expect(CLIText.safeFileName("dining.csv") == "dining.csv")
        #expect(CLIText.safeFileName("Finances – Dining – 2026-12-08.csv") == "Finances – Dining – 2026-12-08.csv")
        // Only the last path component counts, and it must be a plain name.
        #expect(CLIText.safeFileName("../../etc/passwd") == "passwd")
        #expect(CLIText.safeFileName("sub/dir/a.csv") == "a.csv")
        for bad in ["", ".", "..", ".hidden", "../", "a:b.csv", "a\0b.csv", "a\nb.csv", "a\u{1B}b.csv", "/"] {
            #expect(CLIText.safeFileName(bad) == nil, "\(bad.debugDescription)")
        }
    }
}
