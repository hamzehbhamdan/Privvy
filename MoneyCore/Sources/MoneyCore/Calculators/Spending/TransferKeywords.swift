import Foundation

/// Description wording that marks a row as money moving between the user's own accounts. One list, shared by
/// `Categorizer` (to file the row under Transfers or Card payments) and `TransferMatcher` (to pair the legs).
public enum TransferKeywords {
    /// Card/loan payment wording.
    public static let paymentPhrases: [String] = [
        "payment thank you", "autopay", "automatic payment", "online payment", "mobile payment",
        "card payment", "credit card payment", "epay",
    ]
    /// Plain account-to-account transfer wording.
    public static let transferPhrases: [String] = [
        "online transfer", "transfer to", "transfer from", "xfer", "internal transfer",
    ]
    /// Wording that points at another of the user's own bank accounts.
    static let ownAccountPhrases: [String] = [
        "savings", "checking", "online transfer", "internal transfer", "transfer to sav", "transfer from sav",
        "transfer to chk", "transfer from chk",
    ]
    /// Payment apps and wires: a transfer through these usually goes to someone else.
    static let peerPhrases: [String] = ["zelle", "venmo", "paypal", "cash app", "cashapp", "apple cash", "wire"]
    /// Wording that is clearly about a card, even when the account kind is unknown.
    static let cardOnlyPhrases: [String] = ["card payment", "payment thank you"]

    static func text(of t: Transaction) -> String {
        "\(t.name) \(t.merchantName ?? "")".lowercased()
    }

    public static func isPaymentLike(_ t: Transaction) -> Bool {
        let s = text(of: t)
        return paymentPhrases.contains { s.contains($0) }
    }

    public static func isTransferLike(_ t: Transaction) -> Bool {
        let s = text(of: t)
        return transferPhrases.contains { s.contains($0) } || paymentPhrases.contains { s.contains($0) }
    }

    /// A payment app or wire: usually money paid to someone else.
    public static func isPeerPayment(_ t: Transaction) -> Bool {
        let s = text(of: t)
        return peerPhrases.contains { s.contains($0) }
    }

    /// Same check for free text, such as a recurring stream's description.
    public static func isPeerPayment(text: String) -> Bool {
        let s = text.lowercased()
        return peerPhrases.contains { s.contains($0) }
    }

    /// Four-digit account endings written as masked numbers: "x4821", "XXXX4821", "*4821", "...4821", "…4821",
    /// "#4821", "ending in 4821", "acct 4821", "CHK 4821", "SAV 4821". Bare numbers (dates, amounts, years) are not.
    public static func maskedDigits(_ t: Transaction) -> [String] {
        let s = text(of: t)
        let pattern = #"(?:(?<![a-z])(?:x+|ending in|ending|acct|account|chk|sav|card)|\*+|\.{2,}|…|#)\s*(\d{4})(?!\d)"#
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = s as NSString
        return re.matches(in: s, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range(at: 1)) }
    }

    /// Whether a plain transfer looks like it went to (or came from) one of the user's own bank accounts: it names
    /// one of their last digits, says savings or checking, or is a bank's own online transfer. Payment apps
    /// (Zelle, Venmo, PayPal) and wires never do, since they usually mean money paid to someone else.
    public static func pointsAtOwnAccount(_ t: Transaction, masks: [String]) -> Bool {
        let s = text(of: t)
        if peerPhrases.contains(where: { s.contains($0) }) { return false }
        if masks.contains(where: { $0.count >= 3 && s.contains($0) }) { return true }
        if let d = t.pfcDetailed?.uppercased(), d.hasSuffix("_SAVINGS") { return true }
        return ownAccountPhrases.contains { s.contains($0) }
    }

    /// Category for a description-only match: `.cardPayment` on a card/loan account or with payment wording,
    /// otherwise `.transfer`. Nil when the description says nothing.
    public static func category(for t: Transaction, onLiabilityAccount: Bool) -> CategoryID? {
        guard isTransferLike(t) else { return nil }
        if onLiabilityAccount || isPaymentLike(t) { return .cardPayment }
        return .transfer
    }
}
