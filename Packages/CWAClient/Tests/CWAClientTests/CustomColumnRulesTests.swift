import Testing
@testable import CWAClient

@Suite("custom column values")
struct CustomColumnRulesTests {
    typealias Rules = CustomColumnRules

    @Test func multipleValuesAreRecognisedFromTheListing() {
        #expect(Rules.looksMultiple(listingValues: ["Romance", "Horror,Epistolary"]))
        #expect(!Rules.looksMultiple(listingValues: ["Project Gutenberg", "London, 1897"]))
        #expect(!Rules.looksMultiple(listingValues: []))
        #expect(Rules.items(" Horror, Epistolary ,,") == ["Horror", "Epistolary"])
        #expect(Rules.listingValue(items: ["Horror", " Epistolary", ""]) == "Horror,Epistolary")
    }

    @Test func equalityPerKind() {
        #expect(Rules.isEqual(.text, multiple: true, "Horror,Epistolary", "Epistolary, Horror"))
        #expect(!Rules.isEqual(.text, multiple: false, "Horror,Epistolary", "Epistolary, Horror"))
        #expect(Rules.isEqual(.integer, multiple: false, "02", "2"))
        #expect(Rules.isEqual(.decimal, multiple: false, "12.5", "12.50"))
        #expect(!Rules.isEqual(.decimal, multiple: false, "12.5", "12.51"))
        #expect(Rules.isEqual(.bool, multiple: false, "True", "true"))
        #expect(!Rules.isEqual(.bool, multiple: false, "", "False"), "unset is not No")
        #expect(Rules.isEqual(.rating, multiple: false, "", "0"))
        #expect(Rules.isEqual(.date, multiple: false, "2024-10-31", "2024-10-31 00:00:00"))
        #expect(Rules.isEqual(.comments, multiple: false, "<p>a</p>\n<p>b</p>", "<p>a</p><p>b</p>"))
        #expect(!Rules.isEqual(.enumeration(options: ["A", "a"]), multiple: false, "A", "a"))
    }

    @Test func routeValuesPerKind() {
        #expect(Rules.routeValue(.rating, multiple: false, "9") == "4.5")
        #expect(Rules.routeValue(.rating, multiple: false, "10") == "5")
        #expect(Rules.routeValue(.rating, multiple: false, "0") == "")
        #expect(Rules.routeValue(.bool, multiple: false, "false") == "False")
        #expect(Rules.routeValue(.bool, multiple: false, "") == "")
        #expect(Rules.routeValue(.text, multiple: true, "Horror,Epistolary") == "Horror, Epistolary")
        #expect(Rules.routeValue(.text, multiple: false, "  London, 1897 ") == "London, 1897")
        #expect(Rules.routeValue(.date, multiple: false, "2024-10-31") == "2024-10-31")
        #expect(Rules.routeValue(.integer, multiple: false, " 3 ") == "3")
        #expect(Rules.routeValue(.comments, multiple: false, "<p>x</p>") == "<p>x</p>")
    }

    @Test func validationPerKind() {
        let mood = CustomColumnDefinition.Kind.enumeration(options: ["Happy", "Sad", "Tense"])
        #expect(Rules.validate(mood, multiple: false, "Tense") == nil)
        #expect(Rules.validate(mood, multiple: false, "tense") != nil, "the server stores any value; only options are allowed")
        #expect(Rules.validate(mood, multiple: false, "") == nil, "empty clears")
        #expect(Rules.validate(.integer, multiple: false, "3") == nil)
        #expect(Rules.validate(.integer, multiple: false, "3.5") != nil)
        #expect(Rules.validate(.decimal, multiple: false, "3.5") == nil)
        #expect(Rules.validate(.decimal, multiple: false, "abc") != nil)
        #expect(Rules.validate(.bool, multiple: false, "True") == nil)
        #expect(Rules.validate(.bool, multiple: false, "maybe") != nil)
        #expect(Rules.validate(.rating, multiple: false, "9") == nil)
        #expect(Rules.validate(.rating, multiple: false, "11") != nil)
        #expect(Rules.validate(.date, multiple: false, "2024-02-29") == nil)
        #expect(Rules.validate(.date, multiple: false, "2023-02-29") != nil, "the server would store 0101-01-01")
        #expect(Rules.validate(.date, multiple: false, "31/10/2024") != nil)
        #expect(Rules.validate(.date, multiple: false, "0101-01-01") != nil)
        #expect(Rules.validate(.comments, multiple: false, "<p>Read in <b>one</b> sitting.</p>") == nil)
        #expect(Rules.validate(.comments, multiple: false, "<table><tr><td>x</td></tr></table>") != nil)
        #expect(Rules.validate(.text, multiple: true, "horror,Gothic", existing: ["Horror", "Romance"]) != nil, "renames Horror everywhere")
        #expect(Rules.validate(.text, multiple: true, "Horror,Gothic", existing: ["Horror"]) == nil)
        #expect(Rules.validate(.text, multiple: false, "horror", existing: ["Horror"]) == nil, "single text matches exactly")
    }

    @Test func kindsRoundTripThroughTheirStoredName() {
        let kinds: [CustomColumnDefinition.Kind] = [.enumeration(options: ["A"]), .integer, .decimal, .bool, .rating, .date, .comments, .text]
        for kind in kinds {
            #expect(CustomColumnDefinition.Kind(name: kind.name, options: kind.options) == kind)
        }
        #expect(CustomColumnDefinition.Kind(name: "series") == nil)
    }
}
