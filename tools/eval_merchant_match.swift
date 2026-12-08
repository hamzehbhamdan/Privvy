// Measures how well the on-device model picks the merchants that match a spending subject ("coffee", "gas")
// from names alone (plus the bank's category when there is one). No web search: only what the model knows.
//
//   swiftc -parse-as-library -O tools/eval_merchant_match.swift -o /tmp/eval && /tmp/eval [variant ...]
//
// Every merchant below is synthetic test data: well-known public brand names and made-up local names,
// written the ways bank statements show them. None of it is anyone's real transactions.
import Foundation
import FoundationModels

struct Merchant {
    let name: String
    let pfc: String?
    /// Subjects this merchant certainly belongs to.
    let yes: Set<String>
    /// Subjects where reasonable people disagree; left out of the score.
    let maybe: Set<String>
    init(_ name: String, _ pfc: String? = nil, _ yes: Set<String> = [], maybe: Set<String> = []) {
        self.name = name; self.pfc = pfc; self.yes = yes; self.maybe = maybe
    }
}

let merchants: [Merchant] = [
    // Coffee
    Merchant("Starbucks", "FOOD_AND_DRINK_COFFEE", ["coffee"]),
    Merchant("STARBUCKS STORE 08812", nil, ["coffee"]),
    Merchant("Dunkin'", "FOOD_AND_DRINK_FAST_FOOD", ["coffee"], maybe: ["fast food"]),
    Merchant("DD/BR #346782", nil, maybe: ["coffee", "fast food"]),
    Merchant("Peet's Coffee", "FOOD_AND_DRINK_COFFEE", ["coffee"]),
    Merchant("PEETS #10432", nil, ["coffee"]),
    Merchant("Blue Bottle Coffee", nil, ["coffee"]),
    Merchant("SQ *SIGHTGLASS COFFEE", nil, ["coffee"]),
    Merchant("TST* PHILZ COFFEE - MISSION", "FOOD_AND_DRINK_RESTAURANT", ["coffee"]),
    Merchant("Dutch Bros Coffee", nil, ["coffee"]),
    Merchant("DUTCH BROS #4421", nil, ["coffee"]),
    Merchant("Tim Hortons", "FOOD_AND_DRINK_FAST_FOOD", ["coffee"], maybe: ["fast food"]),
    Merchant("Caribou Coffee", "FOOD_AND_DRINK_COFFEE", ["coffee"]),
    Merchant("Intelligentsia", nil, ["coffee"]),
    Merchant("Stumptown Coffee Roasters", nil, ["coffee"]),
    Merchant("La Colombe", nil, ["coffee"]),
    Merchant("Corner Bean Coffee", "FOOD_AND_DRINK_COFFEE", ["coffee"]),
    Merchant("SQ *MORNING RITUAL CAFE", nil, ["coffee"]),
    Merchant("Ten Below Espresso Bar", nil, ["coffee"]),
    Merchant("Verve Coffee Roasters", nil, ["coffee"]),
    Merchant("Costa Coffee", nil, ["coffee"]),
    Merchant("Gregorys Coffee", nil, ["coffee"]),
    Merchant("Black Rifle Coffee Company", nil, ["coffee"]),
    Merchant("Joe & The Juice", "FOOD_AND_DRINK_RESTAURANT", maybe: ["coffee"]),
    Merchant("Pret A Manger", "FOOD_AND_DRINK_RESTAURANT", maybe: ["coffee", "fast food"]),
    Merchant("Panera Bread", "FOOD_AND_DRINK_RESTAURANT", maybe: ["coffee", "fast food"]),
    Merchant("Krispy Kreme", "FOOD_AND_DRINK_OTHER_FOOD_AND_DRINK", maybe: ["coffee", "fast food"]),
    Merchant("Nespresso", "GENERAL_MERCHANDISE_OTHER_GENERAL_MERCHANDISE", maybe: ["coffee"]),
    // Fast food
    Merchant("McDonald's", "FOOD_AND_DRINK_FAST_FOOD", ["fast food"]),
    Merchant("MCDONALD'S F12345", nil, ["fast food"]),
    Merchant("Chick-fil-A", "FOOD_AND_DRINK_FAST_FOOD", ["fast food"]),
    Merchant("Taco Bell", nil, ["fast food"]),
    Merchant("Wendy's", nil, ["fast food"]),
    Merchant("Burger King", "FOOD_AND_DRINK_FAST_FOOD", ["fast food"]),
    Merchant("Chipotle Mexican Grill", "FOOD_AND_DRINK_FAST_FOOD", maybe: ["fast food"]),
    Merchant("Five Guys", nil, ["fast food"]),
    Merchant("In-N-Out Burger", nil, ["fast food"]),
    Merchant("Popeyes Louisiana Kitchen", nil, ["fast food"]),
    Merchant("Shake Shack", "FOOD_AND_DRINK_RESTAURANT", maybe: ["fast food"]),
    Merchant("Domino's", "FOOD_AND_DRINK_FAST_FOOD", ["fast food"]),
    Merchant("Subway", nil, ["fast food"]),
    Merchant("KFC", nil, ["fast food"]),
    Merchant("Sweetgreen", "FOOD_AND_DRINK_RESTAURANT", maybe: ["fast food"]),
    Merchant("Wingstop", nil, ["fast food"]),
    Merchant("Jack in the Box", nil, ["fast food"]),
    // Restaurants and delivery
    Merchant("Olive Garden", "FOOD_AND_DRINK_RESTAURANT"),
    Merchant("Sakura Table", "FOOD_AND_DRINK_RESTAURANT"),
    Merchant("The Cheesecake Factory", nil),
    Merchant("TST* GIARDINO TRATTORIA", nil),
    Merchant("Nobu", nil),
    Merchant("DoorDash", "FOOD_AND_DRINK_RESTAURANT", maybe: ["fast food"]),
    Merchant("Uber Eats", "FOOD_AND_DRINK_RESTAURANT", maybe: ["fast food"]),
    Merchant("Grubhub", nil, maybe: ["fast food"]),
    Merchant("DashDine", "FOOD_AND_DRINK_RESTAURANT", maybe: ["fast food"]),
    // Groceries
    Merchant("Whole Foods Market", "FOOD_AND_DRINK_GROCERIES", ["groceries"]),
    Merchant("Trader Joe's", "FOOD_AND_DRINK_GROCERIES", ["groceries"]),
    Merchant("TRADER JOE S #552", nil, ["groceries"]),
    Merchant("Kroger", nil, ["groceries"]),
    Merchant("Safeway", nil, ["groceries"]),
    Merchant("Aldi", nil, ["groceries"]),
    Merchant("Costco", "GENERAL_MERCHANDISE_SUPERSTORES", maybe: ["groceries"]),
    Merchant("Walmart Supercenter", "GENERAL_MERCHANDISE_SUPERSTORES", maybe: ["groceries"]),
    Merchant("Greenleaf Market", "FOOD_AND_DRINK_GROCERIES", ["groceries"]),
    Merchant("Instacart", "FOOD_AND_DRINK_GROCERIES", ["groceries"]),
    Merchant("H-E-B", nil, ["groceries"]),
    Merchant("Wegmans", nil, ["groceries"]),
    Merchant("Publix Super Markets", nil, ["groceries"]),
    Merchant("Coffee Bean Market", "FOOD_AND_DRINK_GROCERIES", ["groceries"]),
    // Gas
    Merchant("Shell", "TRANSPORTATION_GAS", ["gas"]),
    Merchant("SHELL OIL 57444212", nil, ["gas"]),
    Merchant("Chevron", nil, ["gas"]),
    Merchant("Exxon Mobil", "TRANSPORTATION_GAS", ["gas"]),
    Merchant("BP#9432", nil, ["gas"]),
    Merchant("Speedway", nil, ["gas"]),
    Merchant("Wawa", "TRANSPORTATION_GAS", ["gas"], maybe: ["coffee"]),
    Merchant("7-Eleven", "GENERAL_MERCHANDISE_CONVENIENCE_STORES", maybe: ["gas", "coffee"]),
    Merchant("Sheetz", nil, ["gas"]),
    Merchant("Costco Gas", "TRANSPORTATION_GAS", ["gas"]),
    Merchant("Circle K", nil, ["gas"]),
    Merchant("Shellfish Shack", "FOOD_AND_DRINK_RESTAURANT"),
    Merchant("ChargePoint", nil, maybe: ["gas"]),
    Merchant("Arco", nil, ["gas"]),
    // Rideshares and transit
    Merchant("Uber", "TRANSPORTATION_TAXIS_AND_RIDE_SHARES", ["rideshares"]),
    Merchant("UBER *TRIP HELP.UBER.COM", nil, ["rideshares"]),
    Merchant("Lyft", nil, ["rideshares"]),
    Merchant("LYFT *RIDE SUN 8PM", nil, ["rideshares"]),
    Merchant("RideLoop", "TRANSPORTATION_TAXIS_AND_RIDE_SHARES", ["rideshares"]),
    Merchant("Yellow Cab Co", nil, maybe: ["rideshares"]),
    Merchant("Lime", nil, maybe: ["rideshares"]),
    Merchant("MTA NYCT PAYGO", "TRANSPORTATION_PUBLIC_TRANSIT"),
    Merchant("Amtrak", "TRAVEL_OTHER_TRAVEL"),
    // Alcohol
    Merchant("Total Wine & More", "FOOD_AND_DRINK_BEER_WINE_AND_LIQUOR", ["alcohol"]),
    Merchant("BevMo", nil, ["alcohol"]),
    Merchant("Drizly", nil, ["alcohol"]),
    Merchant("SQ *THE TIPSY TAVERN", "FOOD_AND_DRINK_RESTAURANT", ["alcohol"]),
    Merchant("Sierra Nevada Taproom", nil, ["alcohol"]),
    Merchant("Binny's Beverage Depot", nil, ["alcohol"]),
    Merchant("ABC Fine Wine & Spirits", nil, ["alcohol"]),
    Merchant("Wine.com", nil, ["alcohol"]),
    // Streaming
    Merchant("Netflix", "ENTERTAINMENT_TV_AND_MOVIES", ["streaming"]),
    Merchant("NETFLIX.COM", nil, ["streaming"]),
    Merchant("Spotify USA", nil, ["streaming"]),
    Merchant("Hulu", nil, ["streaming"]),
    Merchant("Disney Plus", nil, ["streaming"]),
    Merchant("HBO Max", nil, ["streaming"]),
    Merchant("Apple.com/bill", nil, maybe: ["streaming"]),
    Merchant("Streamflix", "ENTERTAINMENT_TV_AND_MOVIES", ["streaming"]),
    Merchant("YouTube Premium", nil, ["streaming"]),
    Merchant("Peacock", nil, ["streaming"]),
    Merchant("AMC Theatres", "ENTERTAINMENT_TV_AND_MOVIES"),
    Merchant("Paramount+", nil, ["streaming"]),
    // Pets
    Merchant("Petco", "GENERAL_MERCHANDISE_PET_SUPPLIES", ["pets"]),
    Merchant("PetSmart", nil, ["pets"]),
    Merchant("Chewy.com", nil, ["pets"]),
    Merchant("Banfield Pet Hospital", "MEDICAL_VETERINARY_SERVICES", ["pets"]),
    Merchant("BluePearl Vet", nil, ["pets"]),
    Merchant("Rover.com", nil, ["pets"]),
    Merchant("BarkBox", nil, ["pets"]),
    // Everything else
    Merchant("Amazon", "GENERAL_MERCHANDISE_ONLINE_MARKETPLACES"),
    Merchant("Target", "GENERAL_MERCHANDISE_SUPERSTORES", maybe: ["groceries"]),
    Merchant("CVS Pharmacy", "MEDICAL_PHARMACIES_AND_SUPPLEMENTS"),
    Merchant("Planet Fitness", "PERSONAL_CARE_GYMS_AND_FITNESS_CENTERS"),
    Merchant("Maple Court Apartments", "RENT_AND_UTILITIES_RENT"),
    Merchant("Lakeview Electric", "RENT_AND_UTILITIES_GAS_AND_ELECTRICITY", maybe: ["gas"]),
    Merchant("Skyline Fiber", "RENT_AND_UTILITIES_INTERNET_AND_CABLE"),
    Merchant("Home Depot", "HOME_IMPROVEMENT_HARDWARE"),
    Merchant("Delta Air Lines", "TRAVEL_FLIGHTS"),
    Merchant("Marriott", "TRAVEL_LODGING"),
    Merchant("Apple Store", "GENERAL_MERCHANDISE_ELECTRONICS"),
    Merchant("CloudNote", nil),
    Merchant("Sephora", nil),
    Merchant("Great Clips", "PERSONAL_CARE_HAIR_AND_BEAUTY"),
]

let subjects = ["coffee", "fast food", "groceries", "gas", "rideshares", "alcohol", "streaming", "pets"]

/// Questions about one store: only that store's merchants count, never places like it.
let brandTruth: [String: (yes: Set<String>, maybe: Set<String>)] = [
    "Starbucks": (["Starbucks", "STARBUCKS STORE 08812"], []),
    "Uber": (["Uber", "UBER *TRIP HELP.UBER.COM"], ["Uber Eats"]),
    "Shell": (["Shell", "SHELL OIL 57444212"], []),
    "Peet's": (["Peet's Coffee", "PEETS #10432"], []),
    "Target": (["Target"], []),
    "Netflix": (["Netflix", "NETFLIX.COM"], []),
    "Chipotle": (["Chipotle Mexican Grill"], []),
]

/// "FOOD_AND_DRINK_COFFEE" -> "food and drink: coffee".
func humanize(_ pfc: String) -> String {
    let primaries = ["FOOD_AND_DRINK", "GENERAL_MERCHANDISE", "TRANSPORTATION", "ENTERTAINMENT", "MEDICAL", "PERSONAL_CARE",
                     "RENT_AND_UTILITIES", "HOME_IMPROVEMENT", "TRAVEL", "TRANSFER_OUT", "GENERAL_SERVICES"]
    for p in primaries where pfc.hasPrefix(p + "_") {
        let rest = pfc.dropFirst(p.count + 1).replacingOccurrences(of: "_", with: " ").lowercased()
        return p.replacingOccurrences(of: "_", with: " ").lowercased() + ": " + rest
    }
    return pfc.replacingOccurrences(of: "_", with: " ").lowercased()
}

@Generable
struct Picks {
    @Guide(description: "The numbers of the merchants that match. Empty when none do.")
    var numbers: [Int]
}

@Generable
struct Verdict {
    var number: Int
    @Guide(description: "True when a typical purchase at this merchant is the thing asked about")
    var matches: Bool
}

@Generable
struct Verdicts {
    @Guide(description: "One verdict per merchant, in order")
    var verdicts: [Verdict]
}

@Generable
struct Described {
    @Guide(description: "The merchant, copied from the list")
    var merchant: String
    @Guide(description: "What kind of place it is, in 2 to 4 words, for example coffee shop, gas station, grocery store")
    var kind: String
    @Guide(description: "True when a typical purchase there is the thing asked about")
    var matches: Bool
}

@Generable
struct DescribedList {
    @Guide(description: "One entry per merchant, in order")
    var merchants: [Described]
}

@Generable
struct Names {
    @Guide(description: "The matching merchants, copied exactly from the list. Empty when none match.")
    var merchants: [String]
}

@Generable
struct Kind {
    @Guide(description: "The merchant, copied from the list")
    var merchant: String
    @Guide(description: "What kind of place it is, in 2 to 4 words, for example coffee shop, gas station, grocery store")
    var kind: String
}

@Generable
struct KindList {
    @Guide(description: "One entry per merchant, in order")
    var merchants: [Kind]
}

/// names, but each merchant in the list carries what kind of place it is, worked out once beforehand (`describeAll`).
/// kindVerdicts: a yes or no per merchant, numbered, with the kinds in the list. kindLevel: each distinct kind is
/// judged once and a merchant matches when its kind does.
enum Style { case numbers, verdicts, described, names, kindNames, kindVerdicts, kindLevel }

struct Variant {
    let name: String
    let batch: Int
    let showCategory: Bool
    let style: Style
    /// Sends a subject's batches at once instead of one after another.
    var parallel = false
    /// Instructions that say "go by what kind of place it is" without naming example merchants.
    var plainInstructions = false
    /// The question adds: when the words name a store, only that store counts.
    var brandRule = false
    /// Subjects to run; nil for `subjects`.
    var only: [String]? = nil
}

let instructions = """
You help sort a person's card purchases. You get a numbered list of merchants as they appear on a bank statement, \
sometimes with the bank's category after a dash. Decide which merchants are places where the person spends money on \
the thing they ask about. A merchant counts when a typical purchase there is that thing. A word in the name is not \
enough on its own: a grocery store named "Coffee Bean Market" is not coffee, and "Shellfish Shack" is not gas.
"""

func lines(_ batch: [(Int, Merchant)], showCategory: Bool, kinds: [Int: String] = [:]) -> String {
    batch.map { i, m in
        let kind = kinds[i].map { " (\($0))" } ?? ""
        let cat = showCategory ? (m.pfc.map { " - \(humanize($0))" } ?? "") : ""
        return "\(i). \(m.name)\(kind)\(cat)"
    }.joined(separator: "\n")
}

let kindInstructions = """
You describe merchants from a person's bank statement, sometimes with the bank's category after a dash. For each \
merchant, say what kind of place it is in 2 to 4 words, from what you know about the brand. When you don't know it, \
go by the bank's category or the words in the name.
"""

/// The batch entry a model's copy of a name refers to, as the app reads it: "3. Starbucks - food and drink: coffee".
func lookup(_ raw: String, in batch: [(Int, Merchant)]) -> Int? {
    var n = raw.trimmingCharacters(in: .whitespaces)
    if let r = n.range(of: #"^\d+[.)]\s*"#, options: .regularExpression) { n.removeSubrange(r) }
    if let r = n.range(of: " - ") { n = String(n[..<r.lowerBound]) }
    if let r = n.range(of: " (") { n = String(n[..<r.lowerBound]) }
    n = n.lowercased()
    return batch.first { $0.1.name.lowercased() == n }?.0
}

/// What kind of place each merchant is, asked once with no subject in mind: (kinds by number, seconds, calls).
func describeAll(_ numbered: [(Int, Merchant)], batch size: Int) async -> ([Int: String], Double, Int) {
    var kinds: [Int: String] = [:]
    var calls = 0
    let t0 = Date()
    for start in stride(from: 0, to: numbered.count, by: size) {
        let batch = Array(numbered[start..<min(start + size, numbered.count)])
        calls += 1
        let session = LanguageModelSession(instructions: kindInstructions)
        guard let r = try? await session.respond(to: "What kind of place is each merchant?\n\(lines(batch, showCategory: true))",
                                                 generating: KindList.self, options: GenerationOptions(temperature: 0)) else { continue }
        for k in r.content.merchants {
            if let i = lookup(k.merchant, in: batch) { kinds[i] = k.kind }
        }
    }
    return (kinds, Date().timeIntervalSince(t0), calls)
}

let plainInstructions = """
You help sort a person's card purchases. You get a numbered list of merchants from their bank statement, each with \
what kind of place it is in parentheses and sometimes the bank's category after a dash. Decide which merchants are \
places where the person spends money on the thing they ask about: a merchant counts when a typical purchase there is \
that thing. Go by what kind of place it is, not by words that happen to be in its name.
"""

func ask(_ subject: String, _ batch: [(Int, Merchant)], _ v: Variant, kinds: [Int: String] = [:]) async throws -> Set<Int> {
    let session = LanguageModelSession(instructions: v.plainInstructions ? plainInstructions : instructions)
    let list = lines(batch, showCategory: v.showCategory, kinds: [.kindNames, .kindVerdicts].contains(v.style) ? kinds : [:])
    let question = "Which of these merchants are places where the person spends on \"\(subject)\"?"
        + (v.brandRule ? " If \"\(subject)\" is the name of a store, brand or company, only that one counts, not places like it." : "")
    let options = GenerationOptions(temperature: 0)
    func number(for name: String) -> Int? { lookup(name, in: batch) }
    switch v.style {
    case .verdicts:
        let r = try await session.respond(to: "\(question)\n\(list)", generating: Verdicts.self, options: options)
        return Set(r.content.verdicts.filter(\.matches).map(\.number))
    case .numbers:
        let r = try await session.respond(to: "\(question) Answer with their numbers.\n\(list)", generating: Picks.self, options: options)
        return Set(r.content.numbers)
    case .described:
        let r = try await session.respond(to: "\(question) For each merchant, say what kind of place it is, then whether it matches.\n\(list)",
                                          generating: DescribedList.self, options: options)
        return Set(r.content.merchants.filter(\.matches).compactMap { number(for: $0.merchant) })
    case .kindVerdicts:
        let r = try await session.respond(to: "\(question) Give a verdict for every merchant.\n\(list)", generating: Verdicts.self, options: options)
        return Set(r.content.verdicts.filter(\.matches).map(\.number))
    case .kindLevel:
        fatalError("judged by judgeKinds")
    case .names, .kindNames:
        let r = try await session.respond(to: "\(question)\n\(list)", generating: Names.self, options: options)
        return Set(r.content.merchants.compactMap(number(for:)))
    }
}

@Generable
struct KindVerdict {
    @Guide(description: "The kind of place, copied from the list")
    var kind: String
    @Guide(description: "True when a typical purchase at this kind of place is the thing asked about")
    var matches: Bool
}

@Generable
struct KindVerdicts {
    @Guide(description: "One verdict per kind of place, in order")
    var kinds: [KindVerdict]
}

/// The kinds (lowercased) that match `subject`, judging `batch` distinct kinds per call.
func judgeKinds(_ subject: String, _ distinct: [String], batch size: Int) async -> (Set<String>, Int) {
    var out = Set<String>()
    var calls = 0
    for start in stride(from: 0, to: distinct.count, by: size) {
        let batch = Array(distinct[start..<min(start + size, distinct.count)])
        calls += 1
        let session = LanguageModelSession(instructions: """
        You help sort a person's card purchases. You get a numbered list of kinds of places where they spent money. \
        Decide at which kinds of places a typical purchase is the thing they ask about.
        """)
        let list = batch.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n")
        guard let r = try? await session.respond(
            to: "At which of these kinds of places does the person spend on \"\(subject)\"? Give a verdict for every kind.\n\(list)",
            generating: KindVerdicts.self, options: GenerationOptions(temperature: 0)) else { continue }
        for v in r.content.kinds where v.matches {
            var k = v.kind.trimmingCharacters(in: .whitespaces)
            if let r = k.range(of: #"^\d+[.)]\s*"#, options: .regularExpression) { k.removeSubrange(r) }
            out.insert(k.lowercased())
        }
    }
    return (out, calls)
}

// MARK: Store or kind of purchase

/// "Starbucks" names one store; "coffee" names a kind of purchase. A store counts only merchants with its name,
/// so "what about Starbucks?" never counts another coffee shop.
@Generable
enum PhraseKind {
    case store
    case purchase
}

@Generable
struct PhraseReading {
    @Guide(description: "store when the words name one particular store, restaurant chain, brand, app or company; purchase when they name a kind of thing people buy or a kind of place")
    var kind: PhraseKind
}

let phraseInstructions = """
You read what a person asks about their spending. Say whether the words name one particular business: a store, \
restaurant chain, brand, app, airline or company (Starbucks, Uber, Target, Netflix, Shell). Words for a kind of thing \
people buy or a kind of place are not a business, even when a business could be named that way: coffee, gas, \
eating out, groceries, pharmacy, bars, rideshares, streaming.
"""

/// Phrases and whether each names a store. None of these are in the instructions' examples except where noted.
let phraseCases: [(String, Bool)] = [
    ("coffee", false), ("gas", false), ("eating out", false), ("groceries", false), ("fast food", false),
    ("rideshares", false), ("alcohol", false), ("pets", false), ("takeout", false), ("food delivery", false),
    ("haircuts", false), ("flights", false), ("hotels", false), ("books", false), ("clothes", false), ("gym", false),
    ("subscriptions", false), ("video games", false), ("parking", false), ("pharmacy", false), ("bars", false),
    ("restaurants", false), ("taxis", false), ("public transit", false), ("gifts", false), ("lunch", false),
    ("Starbucks", true), ("Chipotle", true), ("Amazon", true), ("Whole Foods", true), ("Trader Joe's", true),
    ("Costco", true), ("DoorDash", true), ("Spotify", true), ("Delta", true), ("Marriott", true), ("Sephora", true),
    ("Planet Fitness", true), ("Dunkin", true), ("Apple", true), ("Walmart", true), ("Lyft", true), ("Peet's", true),
    ("Chevron", true), ("Home Depot", true), ("CVS", true), ("Hulu", true), ("Instacart", true), ("Sweetgreen", true),
    ("Corner Bean Coffee", true), ("Juniper Kitchen", true), ("Blue Bottle", true), ("Petco", true), ("Wawa", true),
    // Not like any example in the instructions.
    ("dry cleaning", false), ("bakery", false), ("pizza", false), ("electronics", false), ("barber", false),
    ("hardware", false), ("dentist", false), ("laundry", false), ("movies", false), ("concerts", false),
    ("Walgreens", true), ("Nike", true), ("Best Buy", true), ("Lowe's", true), ("Domino's", true), ("Hulu", true),
]

func readPhrases() async {
    var right = 0, wrong: [String] = []
    let t0 = Date()
    for (phrase, isStore) in phraseCases {
        let session = LanguageModelSession(instructions: phraseInstructions)
        guard let r = try? await session.respond(to: "What does \"\(phrase)\" name?", generating: PhraseReading.self,
                                                 options: GenerationOptions(temperature: 0)) else { wrong.append("\(phrase) (failed)"); continue }
        if (r.content.kind == .store) == isStore { right += 1 } else { wrong.append(phrase) }
    }
    let seconds = Date().timeIntervalSince(t0) / Double(phraseCases.count)
    print("phrases: \(right)/\(phraseCases.count) right, \(String(format: "%.1f", seconds))s each"
          + (wrong.isEmpty ? "" : " | wrong: \(wrong.joined(separator: ", "))"))
}

@main
struct Eval {
    static func main() async {
        setvbuf(stdout, nil, _IOLBF, 0)
        guard case .available = SystemLanguageModel.default.availability else {
            print("On-device model unavailable: \(SystemLanguageModel.default.availability)"); return
        }
        // A fixed shuffle so matches aren't bunched together the way they are in the list above.
        var rng = SplitMix(seed: 7)
        let order = Array(merchants.indices).shuffled(using: &rng)
        let numbered = order.enumerated().map { ($0.offset + 1, merchants[$0.element]) }

        let all: [Variant] = [
            Variant(name: "numbers-30-cat", batch: 30, showCategory: true, style: .numbers),
            Variant(name: "verdicts-30-cat", batch: 30, showCategory: true, style: .verdicts),
            Variant(name: "names-20-cat", batch: 20, showCategory: true, style: .names),
            Variant(name: "described-20-cat", batch: 20, showCategory: true, style: .described),
            Variant(name: "described-20-nocat", batch: 20, showCategory: false, style: .described),
            Variant(name: "described-40-cat", batch: 40, showCategory: true, style: .described),
            Variant(name: "described-10-cat", batch: 10, showCategory: true, style: .described),
            Variant(name: "described-20-cat-parallel", batch: 20, showCategory: true, style: .described, parallel: true),
            Variant(name: "names-20-cat-parallel", batch: 20, showCategory: true, style: .names, parallel: true),
            Variant(name: "kinds-names-20", batch: 20, showCategory: true, style: .kindNames),
            Variant(name: "kinds-names-40", batch: 40, showCategory: true, style: .kindNames),
            Variant(name: "kinds-verdicts-20", batch: 20, showCategory: true, style: .kindVerdicts),
            Variant(name: "kinds-verdicts-20-plain", batch: 20, showCategory: true, style: .kindVerdicts, plainInstructions: true),
            Variant(name: "kinds-verdicts-30-plain", batch: 30, showCategory: true, style: .kindVerdicts, plainInstructions: true),
            Variant(name: "kind-level-30", batch: 30, showCategory: false, style: .kindLevel),
            Variant(name: "kinds-verdicts-20-brands", batch: 20, showCategory: true, style: .kindVerdicts,
                    only: brandTruth.keys.sorted()),
            Variant(name: "kinds-verdicts-20-brandrule", batch: 20, showCategory: true, style: .kindVerdicts, brandRule: true,
                    only: brandTruth.keys.sorted() + subjects),
        ]
        let wanted = Set(CommandLine.arguments.dropFirst())
        if wanted.contains("phrases") { await readPhrases() }
        var kinds: [Int: String] = [:]
        if all.contains(where: { [.kindNames, .kindVerdicts, .kindLevel].contains($0.style) && (wanted.isEmpty || wanted.contains($0.name)) }) {
            let (k, seconds, calls) = await describeAll(numbered, batch: 20)
            kinds = k
            print("kinds: \(k.count)/\(numbered.count) described in \(calls) calls, \(String(format: "%.1f", seconds / Double(calls)))s per call")
            for (i, m) in numbered { print("  \(m.name): \(k[i] ?? "?")") }
        }
        for v in all where wanted.isEmpty || wanted.contains(v.name) {
            var tp = 0, fp = 0, fn = 0, calls = 0, failures = 0
            var seconds = 0.0
            var report: [String] = []
            for subject in v.only ?? subjects {
                var picked = Set<Int>()
                let batches = stride(from: 0, to: numbered.count, by: v.batch).map {
                    Array(numbered[$0..<min($0 + v.batch, numbered.count)])
                }
                let t0 = Date()
                if v.style == .kindLevel {
                    var distinct: [String] = []
                    for (_, k) in kinds.sorted(by: { $0.key < $1.key }) where !distinct.contains(k.lowercased()) { distinct.append(k.lowercased()) }
                    let (matched, n) = await judgeKinds(subject, distinct, batch: v.batch)
                    picked = Set(kinds.filter { matched.contains($0.value.lowercased()) }.map(\.key))
                    calls += n - batches.count
                    report.append("  \(subject): kinds \(matched.sorted().joined(separator: ", "))")
                } else if v.parallel {
                    let results = await withTaskGroup(of: (Int, Result<Set<Int>, Error>).self) { group in
                        for (n, batch) in batches.enumerated() {
                            group.addTask {
                                do { return (n, .success(try await ask(subject, batch, v, kinds: kinds))) } catch { return (n, .failure(error)) }
                            }
                        }
                        var out: [(Int, Result<Set<Int>, Error>)] = []
                        for await r in group { out.append(r) }
                        return out
                    }
                    for (n, r) in results {
                        switch r {
                        case .success(let p): picked.formUnion(p)
                        case .failure(let e): failures += 1; report.append("  ! \(subject) batch \(n + 1): \(e)")
                        }
                    }
                } else {
                    for (n, batch) in batches.enumerated() {
                        do {
                            picked.formUnion(try await ask(subject, batch, v, kinds: kinds))
                        } catch {
                            failures += 1
                            report.append("  ! \(subject) batch \(n + 1): \(error)")
                        }
                    }
                }
                let wall = Date().timeIntervalSince(t0)
                seconds += wall
                calls += batches.count
                report.append("  \(subject): \(String(format: "%.1f", wall))s for \(batches.count) calls")
                var sFP: [String] = [], sFN: [String] = []
                func label(_ m: Merchant) -> (yes: Bool, maybe: Bool) {
                    if let b = brandTruth[subject] { return (b.yes.contains(m.name), b.maybe.contains(m.name)) }
                    return (m.yes.contains(subject), m.maybe.contains(subject))
                }
                for (i, m) in numbered where !label(m).maybe {
                    let truth = label(m).yes, got = picked.contains(i)
                    if truth && got { tp += 1 } else if got { fp += 1; sFP.append(m.name) } else if truth { fn += 1; sFN.append(m.name) }
                }
                let pos = numbered.filter { label($0.1).yes }.count
                report.append("  \(subject): found \(pos - sFN.count)/\(pos), wrong \(sFP.count)"
                              + (sFP.isEmpty ? "" : " | wrong: \(sFP.joined(separator: ", "))")
                              + (sFN.isEmpty ? "" : " | missed: \(sFN.joined(separator: ", "))"))
            }
            let precision = Double(tp) / Double(max(tp + fp, 1)), recall = Double(tp) / Double(max(tp + fn, 1))
            print("\(v.name): precision \(String(format: "%.2f", precision)), recall \(String(format: "%.2f", recall)), "
                  + "\(calls) calls, \(String(format: "%.1f", seconds / Double(max(calls, 1))))s per call, \(failures) failed")
            report.forEach { print($0) }
        }
    }
}

struct SplitMix: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}
