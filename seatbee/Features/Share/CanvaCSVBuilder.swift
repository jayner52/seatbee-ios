import Foundation

// MARK: - Canva CSV Builder
//
// The two files Canva's Bulk Create accepts. Contents come from ExportData.

enum CanvaExportType: String, CaseIterable, Identifiable {
    case placeCards = "place_cards"
    case tableCards = "table_cards"
    var id: String { rawValue }
}

enum CanvaCSVBuilder {

    /// `{eventName}_canva_{type}.csv` with the event name underscore-mapped
    /// for any non-alphanumeric char, matching web's `(state.event?.name||'seating').replace(/[^a-z0-9]/gi,'_')`.
    static func filename(plan: SeatingPlan, type: CanvaExportType) -> String {
        let allowed = CharacterSet.alphanumerics
        let mapped = plan.name.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }
        let safe = String(mapped).isEmpty ? "seating" : String(mapped)
        return "\(safe)_canva_\(type.rawValue).csv"
    }

    static func placeCardsCSV(plan: SeatingPlan) -> String { ExportData.csv(ExportData.canvaPlaceCardRows(plan)) }

    static func tableCardsCSV(plan: SeatingPlan) -> String { ExportData.csv(ExportData.canvaTableRows(plan)) }
}
