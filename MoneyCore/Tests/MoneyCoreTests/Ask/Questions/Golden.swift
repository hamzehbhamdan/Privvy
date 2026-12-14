import Foundation

/// One typed question from the narrow Ask's third round, with what it answered.
struct GoldenTyped: Decodable {
    let id: String
    let question: String
    let normalized: String
    let type: String
    let details: [String]
    let interpretation: String?
    let answer: String?
    let text: String
    let confirm: String?
    let shown: Bool
}

/// One tapped question and the answer text the narrow Ask gave for it.
struct GoldenTap: Decodable {
    let key: String
    let type: String
    let question: String
    let interpretation: String?
    let text: String
}

/// The recorded answers the new Ask is tested against. They sit in `Ask/Fixtures`.
enum Golden {
    static let typed: [GoldenTyped] = load("round3")
    static let tap: [GoldenTap] = load("tap")

    private static func load<T: Decodable>(_ name: String) -> T {
        guard let url = Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures") else {
            fatalError("Missing golden file \(name).json")
        }
        do {
            return try JSONDecoder().decode(T.self, from: Data(contentsOf: url))
        } catch {
            fatalError("Could not read golden file \(name).json: \(error)")
        }
    }
}
