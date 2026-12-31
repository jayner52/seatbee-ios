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

    /// Deletes a guest everywhere they're mentioned: seat, party, group, rules.
    mutating func removeGuest(_ id: String) {
        guests.removeAll { $0.id == id }
        for i in tables.indices { tables[i].assignments[id] = nil }
        func without(_ entries: [[String: AnyCodable]]?, _ key: String) -> [[String: AnyCodable]]? {
            entries?.map { entry in
                guard let ids = (entry[key]?.value as? [Any])?.compactMap({ $0 as? String }), ids.contains(id) else { return entry }
                var entry = entry
                entry[key] = AnyCodable(ids.filter { $0 != id })
                return entry
            }
        }
        rawParties = without(rawParties, "guestIds")
        rawGroups = without(rawGroups, "members")
        rules = rules.compactMap { rule in
            let count = rule.guests.count + (rule.sideA?.count ?? 0) + (rule.sideB?.count ?? 0)
            var rule = rule
            rule.guests.removeAll { $0 == id }
            rule.sideA?.removeAll { $0 == id }
            rule.sideB?.removeAll { $0 == id }
            let left = rule.guests.count + (rule.sideA?.count ?? 0) + (rule.sideB?.count ?? 0)
            guard left < count else { return rule }
            // What's left must still say something.
            let needsTwo = [.mustTogether, .preferTogether, .mustNot, .seatAdjacent].contains(rule.type)
            if left < (needsTwo ? 2 : 1) { return nil }
            if rule.guests.isEmpty, rule.sideA?.isEmpty == true || rule.sideB?.isEmpty == true { return nil }
            return rule
        }
        syncPartyRules()
    }

    /// Deletes a table and any rule that points at it.
    mutating func removeTable(_ id: String) {
        tables.removeAll { $0.id == id }
        rules.removeAll { $0.tableId == id }
    }

    /// One copy of the plan per room, each with only that room's tables and
    /// objects. A plan with a single room comes back unchanged.
    func splitByRoom() -> [(name: String?, plan: SeatingPlan)] {
        guard let rooms = rawRooms, rooms.count > 1 else { return [(nil, self)] }
        return rooms.compactMap { room in
            guard let id = room["id"]?.value as? String else { return nil }
            var copy = self
            copy.switchRoom(to: id)
            let isActive = id == activeRoomId
            copy.tables.removeAll { $0.roomId != id && !($0.roomId == nil && isActive) }
            copy.objects.removeAll { $0.roomId != id && !($0.roomId == nil && isActive) }
            return (room["name"]?.value as? String, copy)
        }
    }

    /// Who can be offered a seat: never declined guests, and unconfirmed ones
    /// only while "include maybes" is on. Same rule as web's seat picker.
    func canOfferSeat(to guest: Guest) -> Bool {
        if guest.rsvp == .no { return false }
        return (includeMaybes ?? true) || guest.rsvp == .yes
    }
}
