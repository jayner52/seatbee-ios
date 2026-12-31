import Foundation
import Testing
@testable import seatbee

/// Mirrors web's src/lib/nlRules.test.js so the two apps can't drift.
struct NLRulesTests {

    private func proposed(_ json: String) throws -> [AIService.ProposedRuleDTO] {
        try JSONDecoder().decode([AIService.ProposedRuleDTO].self, from: Data(json.utf8))
    }

    private func validate(_ json: String) throws -> (rules: [SeatingRule], dropped: [String]) {
        AIService.validateProposedRules(
            try proposed(json), guestIds: ["a", "b", "c", "d"], tableIds: ["t1"], objectIds: ["o1"], categoryIds: ["c1"])
    }

    private func plan(parties: [[String: AnyCodable]]? = nil, rules: [SeatingRule] = []) -> SeatingPlan {
        let guests = ["a", "b", "c", "d"].map {
            Guest(id: $0, name: "\($0.uppercased()) Guest", categories: [], rsvp: .yes, side: .none, vip: false)
        }
        return SeatingPlan(id: "p", name: "Test", eventType: .wedding, tables: [], guests: guests,
                           rules: rules, objects: [], rawParties: parties)
    }

    @Test(arguments: [
        #"{"type":"create_party","guests":["a","b"]}"#,
        #"{"type":"must_together","guests":["a","b"]}"#,
        #"{"type":"prefer_together","guests":["a","b"]}"#,
        #"{"type":"seat_adjacent","guests":["a","b"]}"#,
        #"{"type":"must_not","sideA":["a"],"sideB":["b"]}"#,
        #"{"type":"must_table","guests":["a"],"tableId":"t1"}"#,
        #"{"type":"near_table","guests":["a"],"tableId":"t1"}"#,
        #"{"type":"near_object","guests":["a"],"objectId":"o1"}"#,
        #"{"type":"category_together","categoryId":"c1"}"#,
    ])
    func keepsEveryTypeThePromptOffers(_ json: String) throws {
        let result = try validate("[\(json)]")
        #expect(result.rules.count == 1)
        #expect(json.contains(result.rules[0].type.rawValue))
        #expect(result.dropped.isEmpty)
    }

    @Test func reportsWhatItCannotUse() throws {
        let result = try validate(#"[{"type":"must_table","guests":["a"],"tableId":"zz","desc":"A at Table 9"}]"#)
        #expect(result.rules.isEmpty)
        #expect(result.dropped.first?.contains("A at Table 9") == true)
    }

    @Test func createsPartyWithLinkedRule() throws {
        var p = plan()
        AIService.applyProposedRules(try validate(#"[{"type":"create_party","guests":["a","b"]}]"#).rules, to: &p)
        let id = p.rawParties?.first?["id"]?.value as? String
        #expect(p.rawParties?.count == 1)
        #expect(p.rules.count == 1)
        #expect(p.rules[0].type == .mustTogether && p.rules[0].source == "party" && p.rules[0].partyId == id)
        // "create_party" is an instruction to us and must never be saved.
        #expect(!p.rules.contains { $0.type == AIService.createPartyType })
    }

    @Test func mergesOverlappingParties() throws {
        let family: [String: AnyCodable] = ["id": AnyCodable("p1"), "name": AnyCodable("Fam"), "guestIds": AnyCodable(["b", "c"])]
        let linked = SeatingRule(id: "r", type: .mustTogether, guests: ["b", "c"], weight: 100, hard: true, enabled: true, partyId: "p1")
        var p = plan(parties: [family], rules: [linked])
        AIService.applyProposedRules(try validate(#"[{"type":"create_party","guests":["a","b"]}]"#).rules, to: &p)
        #expect(p.rawParties?.count == 1)
        #expect((p.rawParties?[0]["guestIds"]?.value as? [String])?.sorted() == ["a", "b", "c"])
        #expect(p.rules.count == 1 && p.rules[0].partyId == "p1")
    }

    @Test func seatTogetherGetsAGroupSoWebShowsIt() throws {
        var p = plan()
        AIService.applyProposedRules(try validate(#"[{"type":"must_together","guests":["a","b"],"desc":"Pals"}]"#).rules, to: &p)
        #expect(p.rules[0].groupId != nil)
        #expect(p.rawGroups?.first?["id"]?.value as? String == p.rules[0].groupId)
    }
}
