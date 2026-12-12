import Foundation

/// The kind of holding, in plain words, from the security type brokers report. The Investments screen's allocation and
/// Ask's investments answer group holdings by it.
public enum AssetClass {
    /// "ETFs", "Stocks", "Bonds"; a type brokers don't name in these words is capitalized, and none is "Other".
    public static func name(_ type: String?) -> String {
        switch type?.lowercased() {
        case "etf": "ETFs"
        case "equity": "Stocks"
        case "mutual fund": "Mutual funds"
        case "fixed income": "Bonds"
        case "cash": "Cash"
        case "cryptocurrency": "Crypto"
        case "derivative": "Options"
        case .some(let t) where !t.isEmpty && t != "other": t.capitalized
        default: "Other"
        }
    }
}
