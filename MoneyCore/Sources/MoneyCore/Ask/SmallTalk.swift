import Foundation

/// Chat that isn't a question about money: greetings, thanks, "ok", goodbyes and "what can you do".
/// Ask answers these itself, without the on-device model or any numbers, so "hi" gets a greeting back
/// instead of a figure pulled from the last question.
public enum SmallTalk: String, CaseIterable, Sendable {
    case greeting, howAreYou, thanks, acknowledgement, farewell, help

    /// The kind of small talk the whole message is, or nil when any part of it asks something else.
    /// "hi" and "thanks so much!" match; "hi, what did I spend this week?" does not.
    public static func classify(_ text: String) -> SmallTalk? {
        var s = text.lowercased()
        for (emoji, word) in [("👋", " hi "), ("🙏", " thanks "), ("👍", " ok "), ("👌", " ok ")] {
            s = s.replacingOccurrences(of: emoji, with: word)
        }
        s = s.replacingOccurrences(of: "’", with: "").replacingOccurrences(of: "'", with: "")
        let words = s.split { !($0.isLetter || $0.isNumber) }.map(String.init)
        guard words.count <= 10 else { return nil }
        // Only punctuation or emoji: not a question, so say what Ask can do.
        guard !words.isEmpty else { return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : .help }

        var kinds: [SmallTalk] = []
        var i = 0
        outer: while i < words.count {
            for length in stride(from: min(Self.longestPhrase, words.count - i), through: 1, by: -1) {
                let phrase = words[i..<(i + length)].joined(separator: " ")
                if let kind = Self.phrases[phrase] {
                    if let kind { kinds.append(kind) }
                    i += length
                    continue outer
                }
            }
            return nil
        }
        // The most useful reply wins: "hi, what can you do?" is a help request.
        return Self.priority.first { kinds.contains($0) }
    }

    /// What Ask says back.
    public var reply: String {
        switch self {
        case .greeting: "Hi! Ask me about your spending, budget, bills, accounts or net worth."
        case .howAreYou: "Doing well, thanks for asking. What would you like to know about your money?"
        case .thanks: "You're welcome. Anything else you'd like to check?"
        case .acknowledgement: "Okay. I'm here if you want to check anything else."
        case .farewell: "Bye for now."
        case .help: Self.topics + " Try one of these:"
        }
    }

    /// What Ask can do, without pointing at questions to tap (`AskAnswer.textAlone`): Siri shows none, and `finances ask`
    /// lists them apart.
    static let topics = "I can answer questions about your spending, budget, upcoming bills, balances and net worth, and draw charts of them."

    /// Whether the reply should offer a few questions to tap.
    public var offersSuggestions: Bool {
        [.greeting, .howAreYou, .help].contains(self)
    }

    private static let priority: [SmallTalk] = [.help, .howAreYou, .thanks, .greeting, .farewell, .acknowledgement]

    /// Phrase to kind; nil marks filler words that can sit around small talk ("hey there", "thanks so much").
    private static let phrases: [String: SmallTalk?] = {
        var out: [String: SmallTalk?] = [:]
        func add(_ kind: SmallTalk?, _ list: [String]) { for p in list { out[p] = .some(kind) } }
        add(.greeting, ["hi", "hii", "hiii", "hello", "helo", "hey", "heya", "hiya", "yo", "sup", "howdy", "greetings",
                        "good morning", "good afternoon", "good evening", "morning", "afternoon", "evening",
                        "whats up", "wassup", "whatsup", "hi hi", "hey hey"])
        add(.howAreYou, ["how are you", "how are u", "how r u", "how are you doing", "how you doing", "hows it going",
                         "how is it going", "how are things", "how do you do", "hru", "you good", "hows your day"])
        add(.thanks, ["thanks", "thank", "thank you", "thank u", "thankyou", "thx", "thanx", "tx", "ty", "tysm", "cheers",
                      "appreciate it", "appreciated", "much appreciated", "many thanks"])
        add(.acknowledgement, ["ok", "okay", "okey", "k", "kk", "okk", "cool", "nice", "great", "awesome", "perfect",
                               "got it", "gotcha", "sounds good", "alright", "all right", "sure", "yes", "yeah", "yep",
                               "yup", "no", "nope", "nah", "makes sense", "i see", "interesting", "wow", "good", "fine",
                               "lol", "haha", "hah", "hmm", "fair enough", "neat", "sweet", "good to know", "noted",
                               "understood", "amazing", "excellent", "good job", "nice one", "love it", "will do",
                               "no thanks", "no thank you", "not now", "never mind", "nevermind"])
        add(.farewell, ["bye", "bye bye", "goodbye", "good bye", "see you", "see ya", "cya", "later", "good night",
                        "goodnight", "talk later", "ttyl", "thats all", "thats it", "im done", "done"])
        add(.help, ["help", "what can you do", "what can i ask", "what can i ask you", "what do you do",
                    "how does this work", "how do i use this", "how do i use you", "what are you", "who are you",
                    "what is this", "how can you help", "what can you help with", "what can you help me with",
                    "can you help", "can you help me", "help me", "examples", "what should i ask",
                    "what questions can i ask", "what can you tell me"])
        add(nil, ["there", "again", "so", "much", "very", "a", "lot", "lots", "really", "oh", "ah", "um", "uh", "well",
                  "just", "please", "pls", "plz", "man", "dude", "bro", "mate", "friend", "buddy", "everyone", "all",
                  "bot", "assistant", "then", "for that", "for this", "for the help", "for your help", "for helping",
                  "for helping me", "very much", "so much", "a lot", "today", "to you", "too", "you too"])
        return out
    }()

    private static let longestPhrase = phrases.keys.map { $0.split(separator: " ").count }.max() ?? 1
}
