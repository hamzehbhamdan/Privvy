// What `finances ask` gets back: who answered, when files are included, and which file names the tool will write.
import Foundation
import Testing
@testable import MoneyCore

@Suite("CLI answer")
struct CLIAnswerTests {
    static let file = CLIExportFile(title: "Dining", filename: "dining.csv", csv: "a,b\r\n1,2\r\n")

    private func make(ollama: String? = nil, computed: Bool = false, help: Bool = false,
                      files: [CLIExportFile] = []) -> CLIAnswer {
        CLIAnswer.make(question: "How much on food?", answer: "You spent $900.00 on Dining in November.\nThat is up.",
                       ollamaModel: ollama, computedDirectly: computed, helpText: help,
                       sources: [CLISource(title: "Spending", detail: "November by category", value: "$900.00"),
                                 CLISource(title: "Budget", detail: "Dining target", value: nil)],
                       followUps: ["What about October?"], exports: [CLIExportNote(title: "Dining", format: "csv")],
                       files: files, note: "One figure is a guess.", demo: false)
    }

    @Test func answeredByOllama() {
        #expect(make(ollama: "gemma4:26b").answeredBy == "ollama:gemma4:26b")
        // Ollama wins over "computed": a message can carry both when a note explains a fallback.
        #expect(make(ollama: "gemma4:26b", computed: true).answeredBy == "ollama:gemma4:26b")
    }

    @Test func answeredByComputed() {
        #expect(make(computed: true).answeredBy == "computed")
    }

    @Test func answeredByApple() {
        #expect(make().answeredBy == "apple")
    }

    /// Finances' help text, shown when nothing could answer, never reads as an answer that was worked out.
    @Test func answeredByHelp() {
        #expect(make(help: true).answeredBy == "help")
        #expect(make(computed: true, help: true).answeredBy == "help")
        #expect(make(computed: true).answeredBy == "computed")
    }

    @Test func noteIsPassedThroughUnchanged() {
        #expect(make().note == "One figure is a guess.")
    }

    @Test func filesEmptyUnlessAsked() {
        #expect(make().files.isEmpty)
        #expect(make(files: [Self.file]).files == [Self.file])
    }

    @Test func answerGolden() throws {
        let answer = make(files: [Self.file])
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
