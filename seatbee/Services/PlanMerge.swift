import Foundation
import Supabase

/// Sends only what changed on this phone, on top of the newest saved plan.
///
/// `base` is how this app last saw the plan, `mine` is how it looks now, and
/// `theirs` is the stored copy. Applying base→mine to `theirs` means fields
/// this app has never heard of survive, and so do other people's edits.
/// `base` and `mine` must come from the same encoder (`SeatingPlan.toPlanData`).
enum PlanMerge {

    static func merge(base: JSONObject, mine: JSONObject, theirs: JSONObject) -> JSONObject {
        guard base != mine else { return theirs }
        var out = object(base: base, mine: mine, theirs: theirs)
        settleWebOnlyFields(&out, base: base, mine: mine, theirs: theirs)
        return out
    }

    // MARK: Generic three-way merge

    private static func value(base: AnyJSON?, mine: AnyJSON?, theirs: AnyJSON?) -> AnyJSON? {
        if mine == base { return theirs }
        guard let theirs, theirs != base else { return mine ?? emptied(base) }

        // A list or map this app cleared encodes as "missing".
        guard let mine = mine ?? emptied(base) else { return nil }
        switch (mine, theirs) {
        case let (.object(m), .object(t)):
            return .object(object(base: base?.objectValue ?? [:], mine: m, theirs: t))
        case let (.array(m), .array(t)):
            return .array(array(base: base?.arrayValue ?? [], mine: m, theirs: t))
        default:
            return mine
        }
    }

    private static func emptied(_ base: AnyJSON?) -> AnyJSON? {
        switch base {
        case .array: return .array([])
        case .object: return .object([:])
        default: return nil
        }
    }

    private static func object(base: JSONObject, mine: JSONObject, theirs: JSONObject) -> JSONObject {
        var out = theirs
        for key in Set(base.keys).union(mine.keys) {
            out[key] = value(base: base[key], mine: mine[key], theirs: theirs[key])
        }
        return out
    }

    private static func array(base: [AnyJSON], mine: [AnyJSON], theirs: [AnyJSON]) -> [AnyJSON] {
        // Things with an ID (guests, tables, rules…) merge one by one.
        if let b = byId(base), let m = byId(mine), let t = byId(theirs) {
            var out: [AnyJSON] = []
            for item in theirs {
                let id = identifier(item)!
                if let kept = m[id] {
                    out.append(value(base: b[id], mine: kept, theirs: item) ?? item)
                } else if b[id] == nil {
                    out.append(item) // added elsewhere
                } // else: deleted here
            }
            for item in mine {
                let id = identifier(item)!
                // New here, or edited here after being deleted elsewhere.
                if t[id] == nil, b[id] != item { out.append(item) }
            }
            return out
        }
        // Lists of IDs or tags merge as sets.
        if let b = strings(base), let m = strings(mine), let t = strings(theirs) {
            let removed = Set(b).subtracting(m)
            let added = m.filter { !b.contains($0) && !t.contains($0) }
            return (t.filter { !removed.contains($0) } + added).map(AnyJSON.string)
        }
        // Outlines, seat maps: only make sense whole.
        return mine
    }

    private static func identifier(_ item: AnyJSON) -> String? { item.objectValue?["id"]?.stringValue }

    private static func byId(_ items: [AnyJSON]) -> [String: AnyJSON]? {
        var out: [String: AnyJSON] = [:]
        for item in items {
            guard let id = identifier(item), out.updateValue(item, forKey: id) == nil else { return nil }
        }
        return out
    }

    private static func strings(_ items: [AnyJSON]) -> [String]? {
        let out = items.compactMap(\.stringValue)
        return out.count == items.count && Set(out).count == out.count ? out : nil
    }

    // MARK: Web-only fields that depend on something this app changed

    private static func settleWebOnlyFields(_ out: inout JSONObject, base: JSONObject, mine: JSONObject, theirs: JSONObject) {
        func changed(_ key: String) -> Bool { base[key] != mine[key] }

        // A new shape or side setting replaces the old seat arrangement.
        if changed("tables"), let was = byId(base["tables"]?.arrayValue ?? []), let now = byId(mine["tables"]?.arrayValue ?? []) {
            mapItems(&out, "tables") { id, table in
                guard let a = was[id]?.objectValue, let b = now[id]?.objectValue else { return }
                if a["type"] != b["type"] || a["oneSide"] != b["oneSide"] { table["seatingLayout"] = nil }
                if a["type"] != b["type"] { table["seatArc"] = nil; table["seatFlip"] = nil }
            }
        }
        // Web trusts guest.partyId before the party's own member list.
        if changed("parties") {
            var partyOf: [String: String] = [:]
            for party in out["parties"]?.arrayValue ?? [] {
                guard let id = identifier(party) else { continue }
                for guest in party.objectValue?["guestIds"]?.arrayValue ?? [] { guest.stringValue.map { partyOf[$0] = id } }
            }
            mapItems(&out, "guests") { id, guest in
                if guest["partyId"] != nil { guest["partyId"] = partyOf[id].map(AnyJSON.string) ?? .null }
            }
        }
        if changed("guests"), let was = byId(base["guests"]?.arrayValue ?? []), let now = byId(mine["guests"]?.arrayValue ?? []) {
            mapItems(&out, "guests") { id, guest in
                guard guest["mealRaw"] != nil, let a = was[id]?.objectValue, let b = now[id]?.objectValue, a["meal"] != b["meal"] else { return }
                guest["mealRaw"] = b["meal"].flatMap { $0.isNil ? nil : $0 } ?? .string("")
            }
        }
        // `event` describes the active room, so its web-only parts move too.
        if changed("activeRoomId"), let old = theirs["activeRoomId"]?.stringValue, let new = mine["activeRoomId"]?.stringValue {
            let keys = ["floorPlanAnalysis", "floorPlanFrame"]
            let leaving = theirs["event"]?.objectValue ?? [:]
            mapItems(&out, "rooms") { id, room in
                if id == old { for k in keys { room[k] = leaving[k] ?? room[k] } }
            }
            let entering = (out["rooms"]?.arrayValue ?? []).first { identifier($0) == new }?.objectValue
            if let entering, var event = out["event"]?.objectValue {
                for k in keys { event[k] = entering[k] ?? .null }
                out["event"] = .object(event)
                for k in ["pan", "zoom"] { if let v = entering[k], !v.isNil { out[k] = v } }
            }
        }
        // A score for a different arrangement is worse than none.
        if ["assignments", "guests", "rules", "parties", "groups"].contains(where: changed) {
            out["genResults"] = nil
            out["aiAnalysis"] = nil
        }
    }

    private static func mapItems(_ out: inout JSONObject, _ key: String, _ body: (String, inout JSONObject) -> Void) {
        guard let items = out[key]?.arrayValue else { return }
        out[key] = .array(items.map { item in
            guard var fields = item.objectValue, let id = fields["id"]?.stringValue else { return item }
            body(id, &fields)
            return .object(fields)
        })
    }
}

extension SeatingPlan {
    /// The plan as this app would save it.
    func encodedData() throws -> JSONObject {
        try JSONDecoder().decode(JSONObject.self, from: JSONEncoder().encode(toPlanData()))
    }

    /// Makes another room the active one. `event.*` and `floorPlanImage` always
    /// describe the active room, so the old room's setup is put away first and
    /// the new one's brought out. Mirrors web's `switchRoom`.
    mutating func switchRoom(to newId: String) {
        guard var rooms = rawRooms, newId != activeRoomId,
              let new = rooms.firstIndex(where: { ($0["id"]?.value as? String) == newId }) else { return }
        func setting(_ key: String, _ value: Any?) -> (String, AnyCodable) { (key, AnyCodable(value ?? NSNull())) }
        if let old = rooms.firstIndex(where: { ($0["id"]?.value as? String) == activeRoomId }) {
            for (key, value) in [
                setting("roomShape", roomShape), setting("roomWidth", roomWidth), setting("roomHeight", roomHeight),
                setting("customRoomPoints", RoomGeometryCoder.encodePoints(customRoomPoints)?.value),
                setting("roomFlipH", roomFlipH ?? false), setting("roomFlipV", roomFlipV ?? false),
                setting("roomZones", RoomGeometryCoder.encodeZones(roomZones)?.value ?? [Any]()),
                setting("floorPlanImage", rawFloorPlanImage?.value),
            ] { rooms[old][key] = value }
        }
        let room = rooms[new]
        func number(_ key: String) -> Double? { (room[key]?.value as? Double) ?? (room[key]?.value as? Int).map(Double.init) }
        roomShape = room["roomShape"]?.value as? String ?? "rect"
        roomWidth = number("roomWidth") ?? 1200
        roomHeight = number("roomHeight") ?? 900
        customRoomPoints = RoomGeometryCoder.decodePoints(room["customRoomPoints"])
        roomFlipH = room["roomFlipH"]?.value as? Bool ?? false
        roomFlipV = room["roomFlipV"]?.value as? Bool ?? false
        roomZones = RoomGeometryCoder.decodeZones(room["roomZones"])
        rawFloorPlanImage = (room["floorPlanImage"]?.value as? String).map { AnyCodable($0) }
        rawRooms = rooms
        activeRoomId = newId
    }
}
