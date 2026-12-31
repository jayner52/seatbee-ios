import Foundation
import Testing
@testable import seatbee

struct PartySyncTests {

    private func plan(members: [String], ruleGuests: [String]?, hard: Bool = true,
                      declined: Set<String> = []) -> SeatingPlan {
        let guests = ["a", "b", "c", "d"].map {
            Guest(id: $0, name: $0, categories: [], rsvp: declined.contains($0) ? .no : .yes, side: .none, vip: false)
        }
        let rules = ruleGuests.map {
            [SeatingRule(id: "r", type: hard ? .mustTogether : .preferTogether, guests: $0,
                         weight: hard ? 100 : 80, hard: hard, enabled: true,
                         desc: "Old", auto: true, source: "party", partyId: "p1")]
        } ?? []
        return SeatingPlan(id: "p", name: "Test", eventType: .wedding, tables: [], guests: guests,
                           rules: rules, objects: [], rawParties: [[
                            "id": AnyCodable("p1"), "name": AnyCodable("Fam"), "guestIds": AnyCodable(members)]])
    }

    @Test func removedGuestIsReleased() {
        var p = plan(members: ["a", "b"], ruleGuests: ["a", "b", "c"], hard: false)
        p.syncPartyRules()
        #expect(p.rules.count == 1 && p.rules[0].guests == ["a", "b"])
        // Strength survives, name follows the party.
        #expect(p.rules[0].type == .preferTogether && !p.rules[0].hard && p.rules[0].weight == 80)
        #expect(p.rules[0].desc == "Fam")
    }

    @Test func addedGuestIsIncludedAndDeclinedOnesAreNot() {
        var p = plan(members: ["a", "b", "c", "d"], ruleGuests: ["a", "b"], declined: ["d"])
        p.syncPartyRules()
        #expect(p.rules[0].guests == ["a", "b", "c"])
    }

    @Test func partyOfOneHasNoRule() {
        var p = plan(members: ["a"], ruleGuests: ["a", "b"])
        p.syncPartyRules(linking: "p1")
        #expect(p.rules.isEmpty)
    }

    @Test func onlyANewPartyGetsARuleCreated() {
        var p = plan(members: ["a", "b"], ruleGuests: nil)
        p.syncPartyRules()
        #expect(p.rules.isEmpty)
        p.syncPartyRules(linking: "p1")
        #expect(p.rules.count == 1 && p.rules[0].partyId == "p1" && p.rules[0].hard)
    }

    @Test func leavesOtherRulesAlone() {
        var p = plan(members: ["a", "b"], ruleGuests: ["a", "b"])
        p.rules.append(SeatingRule(id: "k", type: .mustNot, guests: ["a", "c"], weight: 100, hard: true, enabled: true))
        p.rules.append(SeatingRule(id: "o", type: .mustTogether, guests: ["c", "d"], weight: 100, hard: true, enabled: true, partyId: "gone"))
        p.syncPartyRules()
        #expect(p.rules.map(\.guests) == [["a", "b"], ["a", "c"], ["c", "d"]])
    }

    @Test func seatPickerRespectsMaybes() {
        var p = plan(members: [], ruleGuests: nil)
        var maybe = p.guests[0]
        maybe.rsvp = .pending
        #expect(p.canOfferSeat(to: maybe))
        p.includeMaybes = false
        #expect(!p.canOfferSeat(to: maybe))
        #expect(p.canOfferSeat(to: p.guests[1]))
    }
}
