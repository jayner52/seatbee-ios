import Foundation
import Supabase
import Testing
@testable import seatbee

@MainActor
struct PlanSyncTests {

    /// A pretend server with web's data in it.
    final class FakeRemote: PlanRemote {
        var data: JSONObject
        var stamp = 1
        var offline = false
        var readOnly = false
        var writes = 0
        init(_ data: JSONObject) { self.data = data }
        func fetchRow(id: String) async throws -> PlanRow {
            if offline { throw URLError(.notConnectedToInternet) }
            return PlanRow(data: data, updatedAt: "\(stamp)")
        }
        func write(_ plan: SeatingPlan, data: JSONObject, ifStamp: String) async throws -> String? {
            await Task.yield()
            if offline { throw URLError(.notConnectedToInternet) }
            guard !readOnly, ifStamp == "\(stamp)" else { return nil }
            self.data = data; stamp += 1; writes += 1
            return "\(stamp)"
        }
        func webEdit(_ change: (inout JSONObject) -> Void) { change(&data); stamp += 1 }
    }

    private static let web = #"""
    {"event":{"name":"Wedding","eventType":"wedding","planMode":"full","roomShape":"rect","roomWidth":1200,"roomHeight":900,
              "customRoomPoints":[{"x":0,"y":0},{"x":1200,"y":0},{"x":1200,"y":900},{"x":0,"y":900}],"floorPlanFrame":{"x":1}},
     "guests":[{"id":"a","name":"Ann Lee","display":"Ann","categories":[],"vip":false,"side":"none","rsvp":"yes","partyId":"p1","linkedTo":["b"]},
               {"id":"b","name":"Bob Ray","display":"Bob","categories":[],"vip":false,"side":"none","rsvp":"yes","partyId":"p1"},
               {"id":"c","name":"Cat Fox","display":"Cat","categories":[],"vip":false,"side":"none","rsvp":"yes","partyId":null}],
     "tables":[{"id":"t1","name":"One","type":"rect","seats":6,"x":10.5,"y":20,"rotation":0,"seatingLayout":"banquet","roomId":"r1"},
               {"id":"t2","name":"Two","type":"round","seats":8,"x":300,"y":20,"rotation":0,"seatArc":"half","seatFlip":true,"roomId":"r2"}],
     "rules":[],"objects":[],"categories":[],"groups":[],
     "parties":[{"id":"p1","name":"Pair","guestIds":["a","b"],"auto":true}],
     "assignments":{"a":"t1","b":"t1"},"seatOrders":{"t1":[null,null,"b",null,"a",null]},
     "rooms":[{"id":"r1","name":"Hall","roomShape":"rect","roomWidth":1200,"roomHeight":900,"floorPlanFrame":{"x":1}},
              {"id":"r2","name":"Garden","roomShape":"l","roomWidth":600,"roomHeight":500,"zoom":2,"floorPlanFrame":{"x":2},
               "customRoomPoints":[{"x":0,"y":0},{"x":600,"y":0},{"x":0,"y":500}]}],
     "activeRoomId":"r1","genResults":{"score":9},"zoom":1.5,"_meta":{"isVariant":true},"somethingNew":[1,true,"x"]}
    """#

    private func json(_ text: String) throws -> JSONObject { try JSONDecoder().decode(JSONObject.self, from: Data(text.utf8)) }

    private func open(_ remote: FakeRemote, _ sync: PlanSync) throws -> SeatingPlan {
        let row = AnyJSON.object(["id": "plan", "name": "Wedding", "data": .object(remote.data), "updated_at": .string("\(remote.stamp)")])
        let dto = try JSONDecoder().decode(SeatingPlanDTO.self, from: JSONEncoder().encode(row))
        return sync.loaded(dto.toDomain(), row: PlanRow(data: remote.data, updatedAt: "\(remote.stamp)"))
    }

    private func setUp() throws -> (FakeRemote, PlanSync, SeatingPlan) {
        let remote = FakeRemote(try json(Self.web))
        let sync = PlanSync(remote: remote, retryDelays: [], watchNetwork: false)
        return (remote, sync, try open(remote, sync))
    }

    private func item(_ data: JSONObject, _ list: String, _ id: String) -> JSONObject? {
        data[list]?.arrayValue?.compactMap(\.objectValue).first { $0["id"]?.stringValue == id }
    }

    @Test func savingWithoutChangesLeavesThePlanExactlyAsItWas() async throws {
        let (remote, sync, plan) = try setUp()
        let before = remote.data
        try await sync.save(plan)
        #expect(remote.data == before)
    }

    @Test func oneEditChangesOnlyThatField() async throws {
        let (remote, sync, plan) = try setUp()
        var expected = remote.data
        var p = plan
        p.tables[1].name = "Garden Two"
        try await sync.save(p)
        var tables = expected["tables"]!.arrayValue!
        var t = tables[1].objectValue!; t["name"] = "Garden Two"; tables[1] = .object(t)
        expected["tables"] = .array(tables)
        #expect(remote.data == expected)
    }

    @Test func seatsAreReadAndWritten() async throws {
        let (remote, sync, plan) = try setUp()
        #expect(plan.tables[0].assignments == ["a": 4, "b": 2])
        var p = plan
        p.tables[0].assignments["a"] = 0
        p.tables[1].assignments["c"] = 3
        try await sync.save(p)
        #expect(remote.data["seatOrders"]?.objectValue?["t1"] == ["a", nil, "b", nil, nil, nil])
        #expect(remote.data["assignments"] == ["a": "t1", "b": "t1", "c": "t2"])
        // A score for the old arrangement goes.
        #expect(remote.data["genResults"] == nil)
        #expect(try open(remote, sync).tables[1].assignments == ["c": 3])
    }

    @Test func editsFromBothSidesSurvive() async throws {
        let (remote, sync, plan) = try setUp()
        var refreshed: [String] = []
        sync.onRemoteChange = { refreshed.append($0) }
        remote.webEdit { d in
            var guests = d["guests"]!.arrayValue!
            var b = guests[1].objectValue!; b["notes"] = "Window seat"; guests[1] = .object(b)
            guests.append(["id": "d", "name": "Dee"])
            d["guests"] = .array(guests)
            d["assignments"] = ["a": "t1", "b": "t1", "c": "t2"]
        }
        var p = plan
        p.guests[0].vip = true
        p.guests[1].email = "bob@example.com"
        try await sync.save(p)
        #expect(item(remote.data, "guests", "a")?["vip"] == true)
        #expect(item(remote.data, "guests", "b")?["notes"] == "Window seat")
        #expect(item(remote.data, "guests", "b")?["email"] == "bob@example.com")
        #expect(item(remote.data, "guests", "d") != nil)
        #expect(remote.data["assignments"]?.objectValue?["c"] == "t2")
        #expect(refreshed == ["plan"])
        // The next save from the same screen must not undo the web edits.
        p.guests[2].vip = true
        try await sync.save(p)
        #expect(item(remote.data, "guests", "d") != nil)
        #expect(item(remote.data, "guests", "b")?["notes"] == "Window seat")
    }

    @Test func deletionsAndUndoAreApplied() async throws {
        let (remote, sync, plan) = try setUp()
        var p = plan
        p.guests.removeAll { $0.id == "c" }
        p.tables[0].assignments = [:]
        try await sync.save(p)
        #expect(item(remote.data, "guests", "c") == nil)
        #expect(remote.data["assignments"] == [:])
        try await sync.save(plan) // undo
        #expect(item(remote.data, "guests", "c") != nil)
        #expect(remote.data["assignments"] == ["a": "t1", "b": "t1"])
        #expect(remote.data["seatOrders"]?.objectValue?["t1"] == [nil, nil, "b", nil, "a", nil])
    }

    @Test func offlineEditsAreKeptAndSentLater() async throws {
        let (remote, sync, plan) = try setUp()
        remote.offline = true
        var p = plan
        p.guests[0].vip = true
        await #expect(throws: (any Error).self) { try await sync.save(p) }
        #expect(sync.status == .waiting && sync.hasUnsaved("plan"))
        // Reloading must not replace the unsaved edit on screen.
        #expect(try open(remote, sync).guests[0].vip)
        remote.offline = false
        try await sync.save(p)
        #expect(sync.status == .saved && !sync.hasUnsaved("plan"))
        #expect(item(remote.data, "guests", "a")?["vip"] == true)
    }

    @Test func quickEditsEndOnTheNewest() async throws {
        let (remote, sync, plan) = try setUp()
        let saves = (1...20).map { n in
            var p = plan
            p.tables[0].x = Double(n)
            return Task { try await sync.save(p) }
        }
        for s in saves { try await s.value }
        #expect(item(remote.data, "tables", "t1")?["x"] == 20)
        #expect(sync.status == .saved)
    }

    @Test func viewOnlyAccountIsToldSo() async throws {
        let (remote, sync, plan) = try setUp()
        remote.readOnly = true
        var p = plan
        p.guests[0].vip = true
        await #expect(throws: PlanSync.SyncError.notAllowed) { try await sync.save(p) }
        #expect(sync.status == .notAllowed && remote.writes == 0)
    }

    @Test func newTableShapeDropsTheOldSeatLayout() async throws {
        let (remote, sync, plan) = try setUp()
        var p = plan
        p.tables[1].type = .oval
        try await sync.save(p)
        #expect(item(remote.data, "tables", "t2")?["seatArc"] == nil && item(remote.data, "tables", "t2")?["seatFlip"] == nil)
        #expect(item(remote.data, "tables", "t1")?["seatingLayout"] == "banquet")
    }

    @Test func partyMovesReachWebsPartyLink() async throws {
        let (remote, sync, plan) = try setUp()
        var p = plan
        p.rawParties = [["id": AnyCodable("p1"), "name": AnyCodable("Pair"), "guestIds": AnyCodable(["a", "c"]), "auto": AnyCodable(true)]]
        try await sync.save(p)
        #expect(item(remote.data, "guests", "b")?["partyId"] == .null)
        #expect(item(remote.data, "guests", "c")?["partyId"] == "p1")
    }

    @Test func switchingRoomsKeepsEachRoomsWalls() async throws {
        let (remote, sync, plan) = try setUp()
        var p = plan
        p.roomWidth = 1000
        p.switchRoom(to: "r2")
        try await sync.save(p)
        let event = remote.data["event"]!.objectValue!
        #expect(remote.data["activeRoomId"] == "r2" && event["roomShape"] == "l" && event["roomWidth"] == 600)
        #expect(event["customRoomPoints"]?.arrayValue?.count == 3 && event["floorPlanFrame"] == ["x": 2])
        #expect(event["planMode"] == "full")
        #expect(item(remote.data, "rooms", "r1")?["roomWidth"] == 1000)
        #expect(item(remote.data, "rooms", "r1")?["customRoomPoints"]?.arrayValue?.count == 4)
        #expect(item(remote.data, "rooms", "r1")?["floorPlanFrame"] == ["x": 1])
        p.switchRoom(to: "r1")
        #expect(p.roomWidth == 1000 && p.customRoomPoints?.count == 4)
    }
}
