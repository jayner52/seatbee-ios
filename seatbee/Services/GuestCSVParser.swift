import Foundation

// Shared CSV parser for guest lists. Used by:
//   - Features/Guests/CSVImportSheet (post-onboarding bulk import)
//   - Features/Onboarding/OnboardingView (initial guest seed)
//
// Mirrors the column-detection + dietary-tag inference behaviour of
// `src/lib/guestCsvParser.js` (FIELD_SYNONYMS at line ~7) so iOS reads
// the same exports web users get from The Knot, Zola, Joy, Eventbrite,
// and generic CSVs.

enum GuestCSVParser {

    /// Result of parsing a CSV / pasted text payload.
    struct Result {
        let guests: [Guest]
        let detectedPlatform: String
        let error: String?
    }

    /// Parse CSV / TSV / pasted-text into Guest objects. The output
    /// guests are minimally populated — categories are raw strings (will
    /// later resolve to category IDs in the plan), parties are raw
    /// names (caller can convert to Party objects), dietary tags are
    /// inferred from the dietary free-text column.
    static func parse(_ text: String) -> Result {
        let rows = parseRows(text)
        guard rows.count > 1 else {
            return Result(guests: [], detectedPlatform: "Unknown", error: "File appears empty or has no data rows")
        }

        // Platform detection — driven by header-row keyword sniffing.
        let header = rows[0].joined(separator: ",").lowercased()
        let platform: String
        if header.contains("party") && header.contains("tags") && header.contains("rsvp status") {
            platform = "Joy (WithJoy)"
        } else if header.contains("meal choice") || header.contains("plus one") {
            platform = "Zola"
        } else if header.contains("attending") && header.contains("party name") {
            platform = "The Knot"
        } else if header.contains("ticket type") && header.contains("order") {
            platform = "Eventbrite"
        } else {
            platform = "Generic CSV"
        }

        let headerCols = rows[0]
        // Exports covering several events name columns "Wedding Day - RSVP";
        // the wedding's own column wins. Survey questions aren't guest details.
        func eventPrefix(_ col: String) -> String? {
            col.range(of: " - ").map { col[..<$0.lowerBound].lowercased() }
        }
        func isQuestion(_ col: String) -> Bool { eventPrefix(col) == nil && (col.contains("?") || col.count > 50) }
        func find(_ needles: [String], not excluded: [String] = []) -> Int? {
            let hits = headerCols.indices.filter { i in
                let lc = headerCols[i].lowercased()
                return !isQuestion(lc) && needles.contains { lc.contains($0) } && !excluded.contains { lc.contains($0) }
            }
            return hits.first { eventPrefix(headerCols[$0])?.contains("wedding") == true } ?? hits.first
        }
        // Split first/last name columns (web's downloadable templates use
        // these). When both exist we concatenate; otherwise fall back to a
        // single "Name" / "Guest" column. Match exact tokens here so
        // "First Name" doesn't also satisfy the broader name find().
        func findExact(_ tokens: [String]) -> Int? {
            headerCols.firstIndex { col in
                let lc = col.lowercased().trimmingCharacters(in: .whitespaces)
                return tokens.contains(lc)
            }
        }
        let firstNameIdx  = findExact(["first name", "firstname", "first", "given name"]) ?? find(["first name"])
        let lastNameIdx   = findExact(["last name", "lastname", "last", "surname", "family name"]) ?? find(["last name"])
        let nameIdx = findExact(["name", "full name", "guest name", "guest"])
            ?? find(["name", "guest"], not: ["first", "last", "party", "household", "group", "family", "table", "company", "event", "plus", "+1", "number"])
            ?? 0
        let emailIdx      = find(["email", "e-mail", "e mail"])
        let sideIdx       = find(["side"])
        let mealIdx       = find(["meal", "entree", "entrée", "dinner choice", "food choice", "dinner selection"])
        // Keep "meal" out of dietary so a separate meal column is parsed
        // cleanly. Web does the same split.
        let dietaryIdx    = find(["dietary", "allergies", "allergy", "restrictions"])
        let rsvpIdx       = find(["rsvp", "attending", "attendance", "response"])
        let categoryIdx   = find(["tag", "categor", "groups"])
        let partyIdx      = findExact(["party", "party name", "party/group", "household", "group name", "family group"])
            ?? find(["party", "household"], not: ["wedding party", "size", "number", "count"])
        let vipIdx        = find(["vip"])
        let childIdx      = find(["child", "kid", "minor", "youth"])
        let highChairIdx  = find(["high chair", "highchair", "high-chair"])
        let notesIdx      = find(["note", "comment", "message"])
        let plusOneIdx    = find(["plus one", "plus-one", "+1", "plusone"])

        var guests: [Guest] = []

        for cols in rows.dropFirst() {
            // Resolve name from First+Last when both are present, otherwise
            // from the single Name column.
            let resolvedFirst = colValue(firstNameIdx, cols)
            let resolvedLast  = colValue(lastNameIdx, cols)
            let resolvedName: String
            if resolvedFirst != nil || resolvedLast != nil {
                resolvedName = [resolvedFirst, resolvedLast]
                    .compactMap { $0 }
                    .joined(separator: " ")
            } else {
                guard cols.count > nameIdx else { continue }
                resolvedName = cols[nameIdx].trimmingCharacters(in: .whitespaces)
            }
            let name = resolvedName
            guard !name.isEmpty else { continue }
            let parts = name.split(separator: " ", maxSplits: 1)

            let side: Guest.GuestSide = {
                guard let s = colValue(sideIdx, cols)?.lowercased() else { return .none }
                if s.contains("bride") { return .bride }
                if s.contains("groom") { return .groom }
                if s.contains("both")  { return .both }
                return .none
            }()

            let rsvp = colValue(rsvpIdx, cols).map(rsvpStatus) ?? .unknown

            let categories = colValue(categoryIdx, cols)?
                .split(separator: ",")
                .map { String($0).trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty } ?? []

            let dietaryText = colValue(dietaryIdx, cols)
            let inferredTags = inferDietaryTags(from: dietaryText)

            // Prefer explicit first/last from columns when present.
            let outFirst = resolvedFirst ?? String(parts.first ?? "")
            let outLast: String? = resolvedLast ?? (parts.count > 1 ? String(parts.last ?? "") : nil)
            // Auto-derive display = first token (web parity, App.jsx
            // CSV import line 10443: `display: r.display.trim() ||
            // r.name.trim().split(' ')[0]`). Without this, canvas
            // labels and place cards rendered the full name instead
            // of the abbreviated form web users expect.
            let outDisplay: String = {
                if !outFirst.isEmpty { return outFirst }
                return name.split(separator: " ").first.map(String.init) ?? name
            }()
            guests.append(Guest(
                id: UUID().uuidString,
                name: name,
                firstName: outFirst,
                lastName: outLast,
                email: colValue(emailIdx, cols),
                categories: categories,
                dietary: dietaryText,
                notes: colValue(notesIdx, cols),
                rsvp: rsvp,
                side: side,
                vip: boolColValue(vipIdx, cols),
                accessibility: nil,
                plusOne: plusOneIdx == nil ? nil : boolColValue(plusOneIdx, cols),
                party: colValue(partyIdx, cols),
                display: outDisplay.isEmpty ? nil : outDisplay,
                dietaryTags: inferredTags.isEmpty ? nil : inferredTags,
                highChair: highChairIdx == nil ? nil : boolColValue(highChairIdx, cols),
                isChild: childIdx == nil ? nil : boolColValue(childIdx, cols),
                groupIds: nil,
                isBride: nil,
                isGroom: nil,
                meal: colValue(mealIdx, cols),
                guestCreatedAt: nil
            ))
        }

        return Result(
            guests: guests,
            detectedPlatform: platform,
            error: guests.isEmpty ? "No guests found in the file" : nil
        )
    }

    // MARK: - Flexible entry point
    //
    // Used by both the onboarding paste textarea and the Guest tab's
    // Import sheet. Sniffs the first line for a CSV-header shape:
    //   - If it looks like CSV (commas + name/email/guest/rsvp keyword
    //     in line 1) → run the full GuestCSVParser pipeline above.
    //   - Otherwise → treat each line as one guest. Optional comma-
    //     separated extras after the name join into the dietary
    //     field. No plus-one parsing — Seatbee treats every guest as
    //     a real entry, so a `+1` would need its own line.
    //
    // Both surfaces share this so the paste experience is identical:
    // type "Sarah Chen, vegetarian" and either parser sees the same
    // shape.

    static func parseFlexible(_ text: String) -> Result {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines.union(byteOrderMark))
        guard !trimmed.isEmpty else {
            return Result(guests: [], detectedPlatform: "", error: nil)
        }
        let firstLine = (trimmed.components(separatedBy: .newlines).first ?? "").lowercased()
        let looksLikeCSV = [",", "\t", ";"].contains(where: firstLine.contains) && (
            firstLine.contains("name") || firstLine.contains("email") ||
            firstLine.contains("guest") || firstLine.contains("rsvp")
        )
        if looksLikeCSV {
            return parse(trimmed)
        }
        return parsePlainTextLines(trimmed)
    }

    /// Plain-text-per-line fallback. Each non-empty line is one guest.
    /// `Name` is the first comma-segment; everything after joins into
    /// `dietary`. Names without a space land in `firstName`.
    private static func parsePlainTextLines(_ text: String) -> Result {
        var guests: [Guest] = []
        for (i, rawLine) in text.components(separatedBy: .newlines).enumerated() {
            let line = rawLine.trimmingCharacters(in: .whitespaces.union(byteOrderMark))
            if line.isEmpty { continue }
            if i == 0, ["name", "names", "guest", "guests", "guest name", "full name"].contains(line.lowercased()) { continue }
            let parts = line.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }
            guard let name = parts.first, !name.isEmpty else { continue }
            var dietary: String? = nil
            for extra in parts.dropFirst() where !extra.isEmpty {
                dietary = (dietary == nil ? extra : "\(dietary!), \(extra)")
            }
            let nameParts = name.split(separator: " ", maxSplits: 1)
            let firstToken = String(nameParts.first ?? "")
            let lastToken = nameParts.count > 1 ? String(nameParts.last ?? "") : nil
            // Auto-derive display = first token so canvas / place cards
            // show "Asher" while the form keeps the full "Asher Russell"
            // (matches web's createGuest behaviour at App.jsx:10443).
            // Also infer dietaryTags from the dietary free-text — same
            // path the CSV parser uses, so "Sarah Chen, vegetarian"
            // produces both dietary="vegetarian" AND a vegetarian
            // dietaryTag chip in the Edit Guest UI. Without this, the
            // chip stays unselected even though the text was captured.
            let inferredTags = inferDietaryTags(from: dietary)
            guests.append(Guest(
                id: UUID().uuidString,
                name: name,
                firstName: firstToken,
                lastName: lastToken,
                email: nil, categories: [], dietary: dietary, notes: nil,
                rsvp: .unknown, side: .none, vip: false,
                accessibility: nil, plusOne: nil, party: nil,
                display: firstToken.isEmpty ? nil : firstToken,
                dietaryTags: inferredTags.isEmpty ? nil : inferredTags,
                highChair: nil, isChild: nil, groupIds: nil,
                isBride: nil, isGroom: nil, meal: nil, guestCreatedAt: nil
            ))
        }
        return Result(
            guests: guests,
            detectedPlatform: guests.isEmpty ? "" : "Pasted names",
            error: guests.isEmpty ? "No guests found" : nil
        )
    }

    // MARK: - CSV templates
    //
    // Templates pre-fill all the columns GuestCSVParser recognises so
    // a user without an existing export can download the file, fill
    // it in their own spreadsheet, and re-upload. Two flavours:
    // wedding (mirrors web's `wedding`) + general (mirrors web's
    // `general` — used for celebration / corporate). Onboarding picks
    // by event type; the Import sheet uses the active plan's event
    // type, falling back to wedding.

    enum TemplateType {
        case wedding
        case general
    }

    static func csvTemplateBody(for type: TemplateType) -> String {
        switch type {
        case .wedding:
            return """
            First Name,Last Name,Email,Phone,Party/Group,RSVP,Meal Choice,Dietary Restrictions,VIP,Child,Tags,Notes
            John,Smith,john@email.com,555-0102,Smith Family,Yes,Chicken,,No,No,"Family, Groom",Best man
            Jane,Smith,jane@email.com,555-0103,Smith Family,Yes,Fish,Gluten-free,No,No,"Family, Groom",
            Emily,Johnson,emily@email.com,555-0104,Johnson Party,Yes,Vegetarian,Vegan,No,No,"Friends, Bride",College friend
            Michael,Brown,michael@email.com,,,Maybe,,Nut allergy,No,No,Coworkers,
            David,Lee,david@email.com,555-0101,Lee Family,Yes,Chicken,,Yes,No,"Family, Head Table",Father of the bride
            """
        case .general:
            return """
            First Name,Last Name,Email,Phone,Party/Group,RSVP,VIP,Child,Tags,Dietary Restrictions,Notes
            Alex,Taylor,alex@email.com,555-0120,Taylor Family,Yes,Yes,No,Host,,Guest of honour
            Jordan,Lee,jordan@email.com,,,Yes,No,No,Guest,Vegetarian,
            Morgan,Chen,morgan@email.com,555-0121,Chen Group,Maybe,No,No,Speaker,,Presenting at 3pm
            Casey,Brown,casey@email.com,,,Yes,No,No,Volunteer,Gluten-free,Setup crew
            Riley,Patel,riley@email.com,,Patel Family,Yes,No,No,Guest,,
            """
        }
    }

    static func csvTemplateFilename(for type: TemplateType) -> String {
        switch type {
        case .wedding:  return "seatbee-wedding-template.csv"
        case .general:  return "seatbee-general-template.csv"
        }
    }

    /// Writes the chosen template to the temp directory and returns the
    /// URL. Both onboarding and the Import sheet feed this into a
    /// SwiftUI `ShareLink`.
    static func writeCSVTemplate(for type: TemplateType) -> URL? {
        let body = csvTemplateBody(for: type)
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(csvTemplateFilename(for: type))
        do {
            try body.write(to: url, atomically: true, encoding: .utf8)
            return url
        } catch {
            return nil
        }
    }

    // MARK: - Helpers

    /// Excel starts its UTF-8 files with this invisible character. Left in, it
    /// becomes part of the first column's name.
    private static let byteOrderMark = CharacterSet(charactersIn: "\u{FEFF}")

    enum FileError: LocalizedError {
        case excel, unreadable
        var errorDescription: String? {
            switch self {
            case .excel: return "That's an Excel or Numbers file. Save it as CSV first, then choose the CSV here."
            case .unreadable: return "We couldn't read that file. Try saving it as CSV again."
            }
        }
    }

    /// Reads a guest list file, including older Windows Excel encodings.
    static func readText(from url: URL) throws -> String {
        let data = try Data(contentsOf: url)
        if data.starts(with: [0x50, 0x4B]) || data.starts(with: [0xD0, 0xCF, 0x11, 0xE0]) { throw FileError.excel }
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]), let text = String(data: data, encoding: .utf16) { return text }
        for encoding in [String.Encoding.utf8, .windowsCP1252, .isoLatin1] {
            if let text = String(data: data, encoding: encoding) { return text }
        }
        throw FileError.unreadable
    }

    /// Splits text into rows and cells. Quoted cells may hold commas, line
    /// breaks and doubled quotes. Commas, tabs or semicolons all work.
    static func parseRows(_ text: String) -> [[String]] {
        let text = text.trimmingCharacters(in: byteOrderMark)
        let first = text.prefix { !$0.isNewline }
        let separator = [Character(","), "\t", ";"].max { a, b in
            first.filter { $0 == a }.count < first.filter { $0 == b }.count
        }!
        var rows: [[String]] = [], row: [String] = [], cell = ""
        var quoted = false
        var chars = Array(text)[...]
        func isBlank(_ s: String) -> Bool { s.trimmingCharacters(in: .whitespaces).isEmpty }
        func endRow() {
            row.append(cell); cell = ""
            if !row.allSatisfy(isBlank) { rows.append(row) }
            row = []
        }
        while let c = chars.popFirst() {
            if quoted {
                if c != "\"" { cell.append(c) }
                else if chars.first == "\"" { cell.append(c); chars.removeFirst() }
                else { quoted = false }
            } else if c == "\"", isBlank(cell) { quoted = true; cell = "" }
            else if c == separator { row.append(cell); cell = "" }
            else if c.isNewline { endRow() }
            else { cell.append(c) }
        }
        endRow()
        return rows
    }

    /// "Not attending" contains "attending" and "unknown" contains "no", so
    /// check refusals first and only as whole answers.
    static func rsvpStatus(_ raw: String) -> Guest.RSVPStatus {
        let r = raw.lowercased().replacingOccurrences(of: "\u{2019}", with: "'").trimmingCharacters(in: .whitespaces)
        let refusals = ["decline", "regret", "not attending", "not coming", "can't", "cannot", "won't", "unable"]
        if ["no", "n", "false", "0"].contains(r) || r.hasPrefix("no,") || refusals.contains(where: r.contains) { return .no }
        if r.hasPrefix("not ") || r.hasPrefix("no ") || r.contains("unconfirmed") { return .pending }
        if ["y", "true", "1"].contains(r) || ["yes", "accept", "attending", "confirmed", "coming", "count me in"].contains(where: r.contains) { return .yes }
        return .pending
    }

    private static func colValue(_ idx: Int?, _ row: [String]) -> String? {
        guard let idx, row.count > idx else { return nil }
        let v = row[idx].trimmingCharacters(in: .whitespaces)
        return v.isEmpty ? nil : v
    }

    private static func boolColValue(_ idx: Int?, _ row: [String]) -> Bool {
        guard let raw = colValue(idx, row)?.lowercased() else { return false }
        return ["yes", "y", "true", "1", "✓", "✔", "x", "star"].contains(raw)
    }

    /// Scan a dietary free-text string for known restrictions and emit
    /// canonical tag IDs. Recognises both full words and the common
    /// shorthand abbreviations planners drop into spreadsheets:
    ///   GF / G/F  → gluten-free
    ///   DF / D/F  → dairy-free
    ///   NF        → nut-allergy
    ///   SF        → shellfish-allergy
    ///   V / VG    → vegetarian   (V is the canonical "vegetarian"
    ///                             menu mark; VG is sometimes vegan,
    ///                             but treating it as vegetarian
    ///                             matches the more common usage and
    ///                             "vegan" still wins when the full
    ///                             word appears)
    /// Word-boundary matched (\\b) so we don't tag "GIFT" as gluten-
    /// free or "ANGUS BEEF" as nut-allergy. Web parity: same set of
    /// abbreviations mirrors src/lib/guestCsvParser.js.
    private static func inferDietaryTags(from text: String?) -> [String] {
        guard let text, !text.isEmpty else { return [] }
        let dl = text.lowercased()
        var tags: [String] = []

        // Word-boundary helper. Avoids "vegan" matching "veganistic"
        // (false positive) but more importantly avoids short
        // abbreviations matching arbitrary substrings.
        func contains(_ pattern: String) -> Bool {
            let escaped = NSRegularExpression.escapedPattern(for: pattern)
            return dl.range(of: "\\b\(escaped)\\b", options: .regularExpression) != nil
        }

        if dl.contains("vegan") { tags.append("vegan") }
        else if dl.contains("vegetarian") || contains("v") || contains("vg") {
            tags.append("vegetarian")
        }
        if dl.contains("halal") { tags.append("halal") }
        if dl.contains("kosher") { tags.append("kosher") }
        if dl.contains("gluten") || contains("gf") || contains("g/f") {
            tags.append("gluten-free")
        }
        if dl.contains("dairy") || dl.contains("lactose")
            || contains("df") || contains("d/f") {
            tags.append("dairy-free")
        }
        if dl.contains("nut") || dl.contains("peanut") || contains("nf") {
            tags.append("nut-allergy")
        }
        if dl.contains("shellfish") || dl.contains("shrimp") || dl.contains("prawn")
            || dl.contains("lobster") || dl.contains("crab") || contains("sf") {
            tags.append("shellfish-allergy")
        }
        return tags
    }
}
