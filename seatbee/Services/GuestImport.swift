import Foundation

extension SeatingPlan {
    /// Adds imported guests. A spreadsheet names categories and parties in
    /// words; the plan links them by ID, so match or create each one.
    mutating func addImported(_ imported: [Guest]) {
        guests.append(contentsOf: imported)
        linkImported(Set(imported.map(\.id)))
    }

    mutating func linkImported(_ ids: Set<String>) {
        var categories = rawCategories ?? []
        for i in guests.indices where ids.contains(guests[i].id) {
            var linked: [String] = []
            for label in guests[i].categories {
                let id: String
                if categories.contains(where: { $0["id"]?.value as? String == label }) {
                    id = label
                } else if let match = Self.category(named: label, in: categories) {
                    id = match
                } else {
                    id = UUID().uuidString
                    categories.append([
                        "id": AnyCodable(id), "name": AnyCodable(label), "color": AnyCodable("#C9A961"),
                        "isSystem": AnyCodable(false), "affinityWeight": AnyCodable(65),
                    ])
                }
                if !linked.contains(id) { linked.append(id) }
            }
            guests[i].categories = linked
        }
        if !categories.isEmpty { rawCategories = categories }

        // Two or more people under one party name sit together, as on web.
        func key(_ s: String?) -> String { (s ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        var members: [String: [String]] = [:]
        var order: [String] = []
        for g in guests where ids.contains(g.id) && !key(g.party).isEmpty {
            if members[key(g.party)] == nil { order.append(key(g.party)) }
            members[key(g.party), default: []].append(g.id)
        }
        for name in order {
            let new = members[name]!
            var parties = rawParties ?? []
            let partyId: String
            if let i = parties.firstIndex(where: { key($0["name"]?.value as? String) == name }) {
                let old = (parties[i]["guestIds"]?.value as? [Any])?.compactMap { $0 as? String } ?? []
                partyId = parties[i]["id"]?.value as? String ?? UUID().uuidString
                parties[i]["guestIds"] = AnyCodable(old + new)
            } else {
                guard new.count > 1 else { continue }
                partyId = UUID().uuidString
                let shown = guests.first { $0.id == new[0] }?.party?.trimmingCharacters(in: .whitespacesAndNewlines) ?? name
                parties.append([
                    "id": AnyCodable(partyId), "name": AnyCodable(shown), "guestIds": AnyCodable(new),
                    "priority": AnyCodable(100), "color": AnyCodable("#C9A961"),
                ])
            }
            rawParties = parties
            syncPartyRules(linking: partyId)
        }
    }

    /// Same matching as web's `matchTagToCategory`.
    private static func category(named label: String, in categories: [[String: AnyCodable]]) -> String? {
        func plain(_ s: String) -> String {
            s.lowercased().filter { $0.isLetter || $0.isNumber || $0 == " " }.split(separator: " ").joined(separator: " ")
        }
        let tag = plain(label)
        guard !tag.isEmpty else { return nil }
        let named = categories.compactMap { c -> (id: String, name: String)? in
            guard let id = c["id"]?.value as? String, let name = c["name"]?.value as? String, !plain(name).isEmpty else { return nil }
            return (id, plain(name))
        }
        if let exact = named.first(where: { $0.name == tag }) { return exact.id }
        return named.first { c in
            if c.name == "bride", tag.contains("maid") { return false }
            if c.name == "groom", ["groomsman", "groomsmen", "bestman", "best man"].contains(where: tag.contains) { return false }
            return tag.contains(c.name) || c.name.contains(tag)
        }?.id
    }
}
