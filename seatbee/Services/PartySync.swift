import Foundation

extension SeatingPlan {
    /// Brings each party's linked rule back in line with who is in the party
    /// now. Call after any change to `rawParties` membership or names;
    /// otherwise a guest who left is still held to the old party's table.
    ///
    /// Strength (required vs. preferred) is kept. Declined guests stay out, as
    /// RSVPSheet strips them from rules. A rule left with fewer than two people
    /// is removed. Rules whose party no longer exists are left alone.
    ///
    /// - Parameter linking: a party just created or joined. It gets a rule if
    ///   it has none, so it shows up with a lock toggle on the Rules screen.
    mutating func syncPartyRules(linking newPartyId: String? = nil) {
        let seatable = Set(guests.filter { $0.rsvp != .no }.map(\.id))
        for party in rawParties ?? [] {
            guard let id = party["id"]?.value as? String else { continue }
            let raw = party["guestIds"]?.value
            let ids = (raw as? [String]) ?? (raw as? [Any])?.compactMap { $0 as? String }
            // Older records may keep members elsewhere: don't guess.
            guard let ids else { continue }
            var seen = Set<String>()
            let members = ids.filter { seatable.contains($0) && seen.insert($0).inserted }
            let name = party["name"]?.value as? String

            func isPartyRule(_ r: SeatingRule) -> Bool {
                r.partyId == id && (r.type == .mustTogether || r.type == .preferTogether)
            }
            if members.count < 2 {
                rules.removeAll(where: isPartyRule)
                continue
            }
            for i in rules.indices where isPartyRule(rules[i]) {
                rules[i].guests = members
                if rules[i].auto == true, let name { rules[i].desc = name }
            }
            if id == newPartyId, !rules.contains(where: isPartyRule) {
                rules.append(SeatingRule(
                    id: UUID().uuidString, type: .mustTogether, guests: members,
                    weight: 100, hard: true, enabled: true,
                    desc: name, auto: true, source: "party", partyId: id
                ))
            }
        }
    }

    /// Who can be offered a seat: never declined guests, and unconfirmed ones
    /// only while "include maybes" is on. Same rule as web's seat picker.
    func canOfferSeat(to guest: Guest) -> Bool {
        if guest.rsvp == .no { return false }
        return (includeMaybes ?? true) || guest.rsvp == .yes
    }
}
