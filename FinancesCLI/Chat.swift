// `finances chat`: one connection, one question per line. Each line typed is an `ask` on that connection, and each
// question stands alone. Answers go to stdout only (text, or one JSON object per line); the prompt goes to stderr.
import Darwin
import Foundation
import MoneyCore

enum Chat {
    static func run(_ invocation: CLIInvocation) -> Never {
        let json = invocation.output == .json

        var connection = FinancesCLI.connect(invocation, mayLaunch: true)
        // When the app last heard from this connection: it closes one left quiet for `idleTimeout`.
        var lastHeard = ContinuousClock.now
        while true {
            if FinancesCLI.atTerminal { writeErr("you> ") }
            guard let line = readLine() else { break }
            let question = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if question.isEmpty { continue }
            if question == "exit" || question == "quit" { break }

            var args = invocation.args
            args.question = question
            let response: CLIResponse
            do {
                response = try FinancesCLI.send(.ask, args, on: connection, timeout: .seconds(240))
            } catch {
                // Left quiet too long, the app closed the connection. Connect again once.
                let idle = ContinuousClock.now - lastHeard >= CLIServerTransport.idleTimeout - .seconds(5)
                guard error == .closed, idle else {
                    let failure = FinancesCLI.transportFailure(error)
                    connection.close()
                    fail(failure.kind, failure.message, json: json)
                }
                connection.close()
                connection = FinancesCLI.connect(invocation, mayLaunch: true)
                do { response = try FinancesCLI.send(.ask, args, on: connection, timeout: .seconds(240)) } catch {
                    let failure = FinancesCLI.transportFailure(error)
                    connection.close()
                    fail(failure.kind, failure.message, json: json)
                }
            }
            lastHeard = .now
            if let error = response.error {
                switch error.kind {
                case .usage, .other:
                    // Asking goes on: this line just didn't work.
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
            writeOut(FinancesCLI.render(.answer(answer), invocation))
        }
        connection.close()
        exit(0)
    }
}
