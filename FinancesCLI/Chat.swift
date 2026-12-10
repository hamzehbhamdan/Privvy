// `finances chat`: one connection, one conversation. Each line typed is an `ask` on that connection, so the app keeps
// the chat between lines. Answers go to stdout only (text, or one JSON object per line); the prompt goes to stderr.
import Darwin
import Foundation
import MoneyCore

enum Chat {
    static func run(_ invocation: CLIInvocation) -> Never {
        let json = invocation.output == .json
        SaveFiles.requireFolder(invocation.saveDir, json: json)
        let connection = FinancesCLI.connect(invocation, mayLaunch: true)

        let interactive = isatty(0) != 0 && isatty(2) != 0
        var first = true
        var failedToSave = false
        while true {
            if interactive { writeErr("you> ") }
            guard let line = readLine() else { break }
            let question = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if question.isEmpty { continue }
            if question == "exit" || question == "quit" { break }

            var args = invocation.args
            args.question = question
            args.newChat = first
            first = false
            if interactive { writeErr("Waiting for Touch ID on your Mac…\n") }
            let request = CLIRequest(v: CLICodec.version, op: .ask, interactive: interactive, args: args)
            let response: CLIResponse
            do { response = try connection.exchange(request, timeout: .seconds(240)) } catch {
                let failure = FinancesCLI.transportFailure(error)
                connection.close()
                fail(failure.kind, failure.message, json: json)
            }
            if let error = response.error {
                switch error.kind {
                case .usage, .other:
                    // The chat goes on: this line just didn't work.
                    let text = CLIFormat.renderError(error, json: json)
                    if json { writeOut(text) } else { writeErr(text) }
                    continue
                default:
                    connection.close()
                    fail(error.kind, error.message, json: json)
                }
            }
            guard case .answer(let answer)? = response.data else {
                connection.close()
                fail(.other, "Finances sent an empty answer.", json: json)
            }
            writeOut(CLIFormat.render(.answer(SaveFiles.printable(answer)), as: invocation.output))
            if let dir = invocation.saveDir, !SaveFiles.save(answer, into: dir) { failedToSave = true }
        }
        connection.close()
        exit(failedToSave ? CLIErrorKind.other.exitCode : 0)
    }
}
