import Foundation

/// What the spreadsheets and Canva files say. Port of web's
/// src/lib/exportData.js: change both together.
enum ExportData {

    private static let dietLabels = [
        "vegetarian": "Vegetarian", "vegan": "Vegan", "halal": "Halal", "gluten-free": "Gluten-Free",
        "dairy-free": "Dairy-Free", "nut-allergy": "Nut Allergy", "shellfish-allergy": "Shellfish Allergy", "kosher": "Kosher",
    ]

    /// Ticked restrictions and the free-text note, without saying a thing twice.
    static func dietaryText(_ guest: Guest) -> String {
        func squash(_ s: String) -> String { s.lowercased().filter { $0.isLetter || $0.isNumber } }
        let labels = (guest.dietaryTags ?? []).map { dietLabels[$0] ?? $0 }
        let note = (guest.dietary ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let repeats = note.isEmpty || note.lowercased() == "none"
            || labels.contains { squash($0) == squash(note) } || squash(labels.joined()) == squash(note)
        return (repeats ? labels : labels + [note]).joined(separator: ", ")
    }

    /// The meal as entered. Never guess: "pork tenderloin" is not beef.
    static func mealText(_ guest: Guest) -> String {
        (guest.meal ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func natural(_ a: String, _ b: String) -> Bool {
        a.compare(b, options: [.caseInsensitive, .numeric]) == .orderedAscending
    }

    static func sortedTables(_ plan: SeatingPlan) -> [SeatTable] {
        func rank(_ t: SeatTable) -> Int { t.type == .head ? 0 : t.type == .sweetheart ? 1 : 2 }
        return plan.tables.sorted { rank($0) != rank($1) ? rank($0) < rank($1) : natural($0.name, $1.name) }
    }

    /// Guests at a table in seat order, leaving out anyone not expected.
    static func seated(at table: SeatTable, in plan: SeatingPlan) -> [(guest: Guest, seat: Int)] {
        let byId = Dictionary(plan.guests.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return table.assignments.sorted { $0.value < $1.value }.compactMap { id, seat in
            byId[id].flatMap { plan.canOfferSeat(to: $0) ? ($0, seat + 1) : nil }
        }
    }

    private static func roomNames(_ plan: SeatingPlan) -> [String: String]? {
        guard let rooms = plan.rawRooms, rooms.count > 1 else { return nil }
        return Dictionary(rooms.compactMap { r in
            (r["id"]?.value as? String).map { ($0, r["name"]?.value as? String ?? "Room") }
        }, uniquingKeysWith: { a, _ in a })
    }

    // MARK: Spreadsheets

    static func guestListRows(_ plan: SeatingPlan) -> [[String]] {
        let rooms = roomNames(plan)
        var place: [String: (table: SeatTable, order: Int, seat: Int)] = [:]
        for (order, table) in sortedTables(plan).enumerated() {
            for row in seated(at: table, in: plan) { place[row.guest.id] = (table, order, row.seat) }
        }
        let byId = Dictionary(plan.guests.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var partyNames: [String: String] = [:]
        for party in plan.rawParties ?? [] {
            let ids = (party["guestIds"]?.value as? [Any])?.compactMap { $0 as? String } ?? []
            for id in ids where partyNames[id] == nil {
                partyNames[id] = ids.filter { $0 != id }.compactMap { byId[$0] }
                    .map { $0.display?.isEmpty == false ? $0.display! : $0.name }.joined(separator: "; ")
            }
        }
        func order(_ g: Guest) -> (Int, Int) {
            place[g.id].map { ($0.order, $0.seat) } ?? (g.rsvp == .no ? 1_000_000 : 100_000, 0)
        }
        let guests = plan.guests.sorted { order($0) != order($1) ? order($0) < order($1) : natural($0.name, $1.name) }

        let header = ["Guest Name", "Display Name", "RSVP"] + (rooms == nil ? [] : ["Room"])
            + ["Table", "Seat", "Meal", "Dietary", "Category", "Side", "VIP", "Child", "High Chair", "Party", "Email", "Phone", "Notes"]
        return [header] + guests.map { g in
            let p = place[g.id]
            let rsvp = switch g.rsvp { case .yes: "Yes"; case .no: "No"; case .pending: "Maybe"; case .unknown: "No reply" }
            var row = [g.name, g.display ?? "", rsvp]
            if let rooms { row.append(p?.table.roomId.flatMap { rooms[$0] } ?? "") }
            row += [
                p?.table.name ?? (g.rsvp == .no ? "" : "Unassigned"), p.map { String($0.seat) } ?? "",
                mealText(g), dietaryText(g),
                g.categories.compactMap { plan.canonicalCategoryName(forId: $0) }.joined(separator: "; "),
                g.side == .none ? "" : g.side.rawValue, g.vip ? "Yes" : "",
                g.isChild == true ? "Yes" : "", g.highChair == true ? "Yes" : "",
                partyNames[g.id] ?? "", g.email ?? "", "", g.notes ?? "",
            ]
            return row
        }
    }

    static func tableSummaryRows(_ plan: SeatingPlan) -> [[String]] {
        let rooms = roomNames(plan)
        let expected = plan.guests.filter(plan.canOfferSeat)
        let meals = Set(expected.map(mealText).filter { !$0.isEmpty }).sorted(by: natural)
        func number(_ n: Int) -> String { n == 0 ? "" : String(n) }
        func mealCounts(_ list: [Guest]) -> [String] { meals.map { m in number(list.filter { mealText($0) == m }.count) } }
        func cells(_ list: [Guest]) -> [String] {
            mealCounts(list) + [
                list.filter { !dietaryText($0).isEmpty }.map { "\($0.name): \(dietaryText($0))" }.joined(separator: "; "),
                number(list.filter { $0.highChair == true }.count),
            ]
        }
        func room(_ name: String?) -> [String] { rooms == nil ? [] : [name ?? ""] }

        var rows = [(rooms == nil ? [] : ["Room"]) + ["Table", "Type", "Capacity", "Seated"] + meals + ["Dietary Needs", "High Chairs", "Guests"]]
        var seatedIds = Set<String>()
        for table in sortedTables(plan) {
            let list = seated(at: table, in: plan).map(\.guest)
            seatedIds.formUnion(list.map(\.id))
            rows.append(room(table.roomId.flatMap { rooms?[$0] }) + [table.name, table.type.rawValue, String(table.seats), String(list.count)]
                + cells(list) + [list.map(\.name).joined(separator: "; ")])
        }
        let rest = expected.filter { !seatedIds.contains($0.id) }
        if !rest.isEmpty {
            rows.append(room(nil) + ["(Unassigned)", "", "", String(rest.count)] + cells(rest) + [rest.map(\.name).joined(separator: "; ")])
        }
        let diets = expected.filter { !dietaryText($0).isEmpty }.count
        rows.append([])
        rows.append(room(nil) + ["TOTALS", "", String(plan.tables.reduce(0) { $0 + $1.seats }), String(expected.count)]
            + mealCounts(expected) + [diets == 0 ? "" : "\(diets) guests", number(expected.filter { $0.highChair == true }.count), ""])
        return rows
    }

    // MARK: Canva

    /// Seatbee's Canva template has ten name slots, so a bigger table gets a second card.
    static let canvaSlots = 10

    private static func tableNumber(_ name: String) -> String {
        name.range(of: #"\d+"#, options: .regularExpression).map { String(name[$0]) } ?? name
    }

    static func canvaPlaceCardRows(_ plan: SeatingPlan) -> [[String]] {
        [["GuestName", "TableName", "TableNumber"]] + sortedTables(plan).flatMap { t in
            seated(at: t, in: plan).map { [$0.guest.name, t.name, tableNumber(t.name)] }
        }
    }

    static func canvaTableRows(_ plan: SeatingPlan) -> [[String]] {
        var rows = [["TableName", "TableNumber"] + (1...canvaSlots).map { "Guest\($0)" }]
        for table in sortedTables(plan) {
            let names = seated(at: table, in: plan).map(\.guest.name)
            for start in stride(from: 0, to: names.count, by: canvaSlots) {
                let card = Array(names[start..<min(start + canvaSlots, names.count)])
                rows.append([table.name, tableNumber(table.name)] + card + Array(repeating: "", count: canvaSlots - card.count))
            }
        }
        return rows
    }

    static func csv(_ rows: [[String]]) -> String {
        rows.map { $0.map { "\"\($0.replacingOccurrences(of: "\"", with: "\"\""))\"" }.joined(separator: ",") }.joined(separator: "\r\n")
    }
}
