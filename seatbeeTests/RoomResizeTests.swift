import Foundation
import Testing
@testable import seatbee

struct RoomResizeTests {

    private func plan(shape: String, points: [RoomPoint]?, zones: [RoomZone]? = nil) -> SeatingPlan {
        var p = SeatingPlan(id: "p", name: "Test", eventType: .wedding, tables: [], guests: [], rules: [], objects: [])
        p.roomShape = shape
        p.roomWidth = 1000
        p.roomHeight = 800
        p.customRoomPoints = points
        p.roomZones = zones
        return p
    }

    private let traced = [
        RoomPoint(x: 0, y: 0), RoomPoint(x: 1000, y: 0),
        RoomPoint(x: 900, y: 800, arc: RoomArc(rx: 100, ry: 50, sweep: 1, largeArc: 0)), RoomPoint(x: 0, y: 800),
    ]

    @Test(arguments: ["custom", "rect"]) // web can leave a reshaped room labelled "rect"
    func outlineAndZonesScaleWithTheRoom(_ shape: String) {
        var p = plan(shape: shape, points: traced, zones: [RoomZone(id: "z", label: "Bar", x: 100, y: 100, w: 200, h: 100)])
        p.resizeRoom(shape: shape, width: 2000, height: 1200)
        #expect(p.customRoomPoints == [
            RoomPoint(x: 0, y: 0), RoomPoint(x: 2000, y: 0),
            RoomPoint(x: 1800, y: 1200, arc: RoomArc(rx: 200, ry: 75, sweep: 1, largeArc: 0)), RoomPoint(x: 0, y: 1200),
        ])
        #expect(p.roomZones == [RoomZone(id: "z", label: "Bar", x: 200, y: 150, w: 400, h: 150)])
        #expect(p.roomWidth == 2000 && p.roomHeight == 1200)
    }

    @Test func sameSizeChangesNothing() {
        var p = plan(shape: "custom", points: traced)
        p.resizeRoom(shape: "custom", width: 1000, height: 800)
        #expect(p.customRoomPoints == traced)
    }

    @Test func untouchedPresetIsRedrawn() {
        var p = plan(shape: "circle", points: RoomShapePresets.defaultPoints(shape: "circle", width: 1000, height: 800))
        p.resizeRoom(shape: "circle", width: 2000, height: 800)
        #expect(p.customRoomPoints == RoomShapePresets.defaultPoints(shape: "circle", width: 2000, height: 800))
    }

    @Test func pickingAnotherShapeReplacesTheOutline() {
        var p = plan(shape: "custom", points: traced)
        p.resizeRoom(shape: "l", width: 1000, height: 800)
        #expect(p.customRoomPoints == RoomShapePresets.defaultPoints(shape: "l", width: 1000, height: 800))
        #expect(p.roomShape == "l")
    }

    @Test func roomWithoutASizeYetGetsOne() {
        var p = plan(shape: "rect", points: nil)
        p.roomWidth = nil
        p.roomHeight = nil
        p.resizeRoom(shape: "rect", width: 600, height: 400)
        #expect(p.customRoomPoints?.count == 4 && p.roomWidth == 600)
    }
}
