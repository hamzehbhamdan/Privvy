import Foundation
@testable import MoneyCore

/// Every question type's answer card, as the app would show it for the type's own suggested question, on the
/// synthetic world: the question's words and green words, then the answer as text, rows, chart and places. Free (no
/// model): for design reviews of the cards. `ask-eval cards --out F.json`.
enum Cards {
    struct Part: Codable { var text: String; var blank: Bool }
    struct Row: Codable { var label: String; var cents: Int?; var detail: String; var minus: Bool }
    struct Point: Codable { var label: String; var cents: Int; var estimated: Bool }
    struct Chart: Codable { var title: String; var subtitle: String; var style: String; var points: [Point]; var note: String? }
    struct Card: Codable {
        var kind: String
        var topic: String
        var suggestion: String
        var parts: [Part]
        var text: String?
        var lead: String?
        var rows: [Row]?
        var after: String?
        var chart: Chart?
        var places: [String]
        var unanswered: String?
    }

    @MainActor
    static func run(output: String, insights: Insights) async throws {
        let matcher = MerchantMatcher(persistent: false)
        let day = insights.today
        await matcher.prepare(insights.summary.merchantCandidates(in: DayRange(day.adding(days: -364), day)))
        let qs = Questions(data: AskData(insights: insights, matcher: matcher))
        var cards: [Card] = []
        for kind in QuestionKind.all {
            let reading = await qs.read(NarrowEval.normalized(kind.suggestion, qs), for: kind, fill: nil)
            let parts = qs.sentence(kind, reading).map { p -> Part in
                switch p {
                case .words(let w): Part(text: w, blank: false)
                case .blank(let b): Part(text: b.text, blank: true)
                }
            }
            var card = Card(kind: kind.id, topic: "\(kind.topic)", suggestion: kind.suggestion, parts: parts, places: [])
            if let a = await qs.answer(kind, reading) {
                if let list = a.list {
                    card.lead = list.lead
                    card.rows = list.rows.map { Row(label: $0.label, cents: $0.cents.map { Int($0) }, detail: $0.detail, minus: $0.minus) }
                    card.after = list.after
                } else {
                    card.text = a.text
                }
                if let c = a.chart {
                    card.chart = Chart(title: c.title, subtitle: c.subtitle, style: "\(c.style)",
                                       points: c.points.map { Point(label: $0.label, cents: Int($0.cents), estimated: $0.estimated) },
                                       note: c.note)
                }
                card.places = a.places.map { a.places.count > 1 ? "Check places for \($0.title)" : "Check places" }
            } else {
                card.unanswered = qs.unansweredLine(kind) ?? "This question can't be answered with your data."
            }
            cards.append(card)
        }
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(cards).write(to: URL(fileURLWithPath: output))
        print("cards: \(cards.count) types, \(cards.filter { $0.rows != nil }.count) with rows, "
              + "\(cards.filter { $0.chart != nil }.count) with a chart, \(cards.filter { $0.unanswered != nil }.count) unanswered")
    }
}
