import Foundation
import Testing
@testable import seatbee

@MainActor
struct GuestImportExportTests {

    private func plan(_ json: String = #"{"categories":[{"id":"family","name":"Family"},{"id":"bride","name":"Bride"},{"id":"work","name":"Work"}]}"#) throws -> SeatingPlan {
        let row = #"{"id":"p","name":"Test","data":\#(json)}"#
        return try JSONDecoder().decode(SeatingPlanDTO.self, from: Data(row.utf8)).toDomain()
    }

    @Test(arguments: [
        ("Yes", Guest.RSVPStatus.yes), ("Joyfully Accepts", .yes), ("Attending", .yes), ("y", .yes),
        ("No", .no), ("Not Attending", .no), ("Regretfully Declines", .no), ("Can’t make it", .no), ("No, sorry", .no),
        ("Unknown", .pending), ("No Response", .pending), ("Not yet", .pending), ("Awaiting reply", .pending), ("Maybe", .pending),
    ])
    func rsvpAnswers(answer: String, expected: Guest.RSVPStatus) {
        #expect(GuestCSVParser.rsvpStatus(answer) == expected)
    }

    @Test func excelFileKeepsFirstNamesAndQuotedCells() {
        let text = "\u{FEFF}First Name,Last Name,RSVP,Notes\r\nAnn,Lee,Yes,\"Says \"\"hi\"\",\r\nloudly\"\r\nBob,Ray,Not attending,\r\n"
        let guests = GuestCSVParser.parseFlexible(text).guests
        #expect(guests.map(\.name) == ["Ann Lee", "Bob Ray"])
        #expect(guests[0].notes == "Says \"hi\",\r\nloudly")
        #expect(guests[1].rsvp == .no)
    }

    @Test func otherSeparatorsAndPartyColumnFirst() {
        #expect(GuestCSVParser.parseFlexible("Party Name;Guest Name;Email\nSmiths;Ann Lee;a@x.com").guests.first?.name == "Ann Lee")
        #expect(GuestCSVParser.parseFlexible("Name\tMeal\nAnn Lee\tFish, grilled").guests.first?.meal == "Fish, grilled")
        #expect(GuestCSVParser.parseFlexible("Name\nAnn Lee").guests.map(\.name) == ["Ann Lee"])
    }

    @Test func weddingColumnBeatsOtherEvents() {
        let text = "Name,Bridal Shower - RSVP,Wedding Day - RSVP,Will you join the after party?\nAnn Lee,No,Yes,No"
        let guest = GuestCSVParser.parse(text).guests.first
        #expect(guest?.rsvp == .yes && guest?.party == nil)
    }

    @Test func importLinksCategoriesAndParties() throws {
        var p = try plan()
        p.addImported(GuestCSVParser.parse("""
        Name,Party,Tags
        Ann Lee,Lee Family,"family, Bridesmaids"
        Bob Lee,lee family,Coworkers
        Cat Fox,Fox,Bridesmaids
        """).guests)
        let maids = p.rawCategories?.first { $0["name"]?.value as? String == "Bridesmaids" }?["id"]?.value as? String
        #expect(p.rawCategories?.count == 4 && maids != nil)
        #expect(p.guests.map(\.categories) == [["family", maids!], ["work"], [maids!]])
        #expect(p.rawParties?.count == 1)
        #expect(p.rules.count == 1 && p.rules[0].guests == [p.guests[0].id, p.guests[1].id])
        // A later import joins the same party.
        p.addImported(GuestCSVParser.parse("Name,Party\nDee Lee,Lee Family").guests)
        #expect(p.rawParties?.count == 1 && p.rules[0].guests.count == 3)
    }

    @Test func spreadsheetsShowAllergiesMealsAndSeats() throws {
        let p = try plan(#"""
        {"guests":[{"id":"a","name":"Ann Lee","rsvp":"yes","meal":"Pork tenderloin","dietaryTags":["nut-allergy"],"dietary":"no cilantro"},
                   {"id":"b","name":"Bob Ray","rsvp":"yes","meal":"Fish","dietaryTags":["vegan"],"dietary":"Vegan","highChair":true},
                   {"id":"c","name":"Cat Fox","rsvp":"no","meal":"Fish"}],
         "tables":[{"id":"t10","name":"Table 10","type":"round","seats":4},{"id":"t2","name":"Table 2","type":"round","seats":4}],
         "assignments":{"a":"t2","b":"t2","c":"t2"},"seatOrders":{"t2":["b",null,"a","c"]}}
        """#)
        let list = ExportData.guestListRows(p)
        #expect(Array(list[1][0...7]) == ["Bob Ray", "", "Yes", "Table 2", "1", "Fish", "Vegan", ""])
        #expect(Array(list[2][3...6]) == ["Table 2", "3", "Pork tenderloin", "Nut Allergy, no cilantro"])
        #expect(Array(list[3][2...4]) == ["No", "", ""])
        let tables = ExportData.tableSummaryRows(p)
        #expect(tables[0] == ["Table", "Type", "Capacity", "Seated", "Fish", "Pork tenderloin", "Dietary Needs", "High Chairs", "Guests"])
        #expect(tables[1] == ["Table 2", "round", "4", "2", "1", "1", "Bob Ray: Vegan; Ann Lee: Nut Allergy, no cilantro", "1", "Bob Ray; Ann Lee"])
        #expect(tables.last == ["TOTALS", "", "8", "2", "1", "1", "2 guests", "1", ""])
    }

    @Test func bigTablesGetASecondCanvaCard() throws {
        let guests = (1...12).map { #"{"id":"g\#($0)","name":"Guest \#($0)","rsvp":"yes"}"# }.joined(separator: ",")
        let seats = (1...12).map { #""g\#($0)":"t1""# }.joined(separator: ",")
        let p = try plan(#"{"guests":[\#(guests)],"tables":[{"id":"t1","name":"Table 1","type":"rect","seats":12}],"assignments":{\#(seats)}}"#)
        let rows = ExportData.canvaTableRows(p)
        #expect(rows.count == 3 && rows[2][2] == "Guest 11" && rows[2][4] == "" && rows[2].count == 12)
    }
}
