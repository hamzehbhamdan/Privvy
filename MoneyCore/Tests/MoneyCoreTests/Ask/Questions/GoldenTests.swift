import Testing
import Foundation
@testable import MoneyCore

@Suite struct GoldenTests {
    @Test func goldensLoadAndWorldIsTheEvals() async throws {
        #expect(Golden.typed.count == 228)
        #expect(Golden.typed.filter { $0.answer != nil }.count == 213)
        #expect(Golden.tap.count == 214)
        let ins = try await AskWorld.insights()
        #expect(ins.today == DayKey(2026, 12, 10))
    }
}
