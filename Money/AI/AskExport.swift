import Foundation
import FoundationModels
import MoneyCore

struct ExportTool: Tool {
    let data: AskData
    let log: AskToolLog
    let name = "exportData"
    let description = "Makes a CSV or Excel file of the user's transactions, accounts, holdings, investment activity, net worth or bills, filtered by words, category, account, investment and dates. The app shows the file for them to save or share."

    @Generable
    struct Arguments {
        @Guide(description: "What to export: transactions, accounts, holdings, investment activity, net worth, bills, or everything")
        var what: String
        @Guide(description: "csv or excel")
        var format: String
        @Guide(description: "Store or purchase words, lowercase; empty for none")
        var words: String
        @Guide(description: "Category name; empty for any")
        var category: String
        @Guide(description: "Account name, last 4 digits or kind like checking or credit card; empty for all accounts")
        var account: String
        @Guide(description: "Ticker or fund name; empty for none")
        var investment: String
        @Guide(description: "First day, yyyy-mm-dd; empty unless the user named dates")
        var from: String
        @Guide(description: "Last day, yyyy-mm-dd; empty unless the user named dates")
        var to: String
    }

    func call(arguments a: Arguments) async throws -> String {
        let r = await data.export(what: a.what, format: a.format, words: a.words, category: a.category, account: a.account,
                                  investment: a.investment, from: a.from, to: a.to, context: log.context)
        log.record(r)
        return r.detail
    }
}
