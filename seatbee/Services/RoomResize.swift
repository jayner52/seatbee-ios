import Foundation

/// Resizing a room without losing its outline. Mirrors web's `resizeRoom`
/// (src/App.jsx) and `isPresetOutline` (src/lib/roomGeometry.js).
enum RoomResize {

    /// Still the untouched preset, or has somebody reshaped it? Judged by the
    /// outline, not the label: web keeps the preset's name on some reshaped rooms.
    static func isPreset(_ points: [RoomPoint]?, shape: String, width: Double, height: Double) -> Bool {
        guard let points, points.count >= 3 else { return true }
        guard shape != "custom" else { return false }
        let preset = RoomShapePresets.defaultPoints(shape: shape, width: width, height: height)
        return preset.count == points.count && zip(preset, points).allSatisfy {
            abs($0.x - $1.x) < 2 && abs($0.y - $1.y) < 2 && ($0.arc == nil) == ($1.arc == nil)
        }
    }

    static func scale(_ points: [RoomPoint], x sx: Double, y sy: Double) -> [RoomPoint] {
        points.map { p in
            var q = RoomPoint(x: (p.x * sx).rounded(), y: (p.y * sy).rounded())
            if var arc = p.arc {
                arc.rx *= sx
                arc.ry *= sy
                q.arc = arc
            }
            return q
        }
    }

    static func scale(_ zones: [RoomZone], x sx: Double, y sy: Double) -> [RoomZone] {
        zones.map {
            RoomZone(id: $0.id, label: $0.label, x: ($0.x * sx).rounded(), y: ($0.y * sy).rounded(),
                     w: ($0.w * sx).rounded(), h: ($0.h * sy).rounded())
        }
    }
}

extension SeatingPlan {
    /// Sets the room's size and shape. Reshaped and traced outlines are
    /// stretched to the new size; untouched presets are redrawn. Labelled
    /// areas move with the walls.
    mutating func resizeRoom(shape: String, width: Double, height: Double) {
        guard width > 0, height > 0 else { roomShape = shape; return }
        let oldShape = roomShape ?? "rect"
        let oldW = roomWidth ?? 0, oldH = roomHeight ?? 0
        let known = oldW > 0 && oldH > 0
        let resized = !known || abs(width - oldW) > 1 || abs(height - oldH) > 1
        let sx = known ? width / oldW : 1, sy = known ? height / oldH : 1
        let reshaped = known && !RoomResize.isPreset(customRoomPoints, shape: oldShape, width: oldW, height: oldH)

        if shape == "custom" || (shape == oldShape && reshaped) {
            if resized, let points = customRoomPoints {
                customRoomPoints = RoomResize.scale(points, x: sx, y: sy)
            }
        } else if resized || shape != oldShape || customRoomPoints == nil {
            customRoomPoints = RoomShapePresets.defaultPoints(shape: shape, width: width, height: height)
        }
        if resized, let zones = roomZones {
            roomZones = RoomResize.scale(zones, x: sx, y: sy)
        }
        roomShape = shape
        roomWidth = width
        roomHeight = height
    }
}
