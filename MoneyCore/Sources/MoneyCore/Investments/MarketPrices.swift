import Foundation

/// Historical closes the backfill engine needs. Fetching is the app's job; this is just the data.
public struct MarketPrices: Sendable {
    /// securityID → daily closes, split-adjusted (Yahoo "close").
    public var bySecurity: [String: [IndexClose]]
    /// S&P 500 daily closes.
    public var index: [IndexClose]?

    public init(bySecurity: [String: [IndexClose]] = [:], index: [IndexClose]? = nil) {
        self.bySecurity = bySecurity
        self.index = index
    }
}
