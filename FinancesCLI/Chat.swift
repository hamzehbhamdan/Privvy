// `finances chat` arrives with the ask-and-chat work; until then it only says so.
import Foundation
import MoneyCore

enum Chat {
    static func run(_ invocation: CLIInvocation) -> Never {
        fail(.other, "chat isn't available yet.", json: invocation.output == .json)
    }
}
