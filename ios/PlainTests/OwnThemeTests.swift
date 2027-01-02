import XCTest
import UIKit
@preconcurrency @testable import PlainKit
@testable import PlainPhone

/// Themes that were added, and the font a theme brings. Harbor and its maker are invented.
@MainActor
final class OwnThemeTests: XCTestCase {
    private static let dark=##""dark": {"page": "#14232B", "text": "#DDE8EC", "accent": "#7FC1DB"}"##
    private func file(_ name:String="Harbor",font:String?="System Serif",accent:String="#2F6F8A") -> Data {
        Data(##"{"name": "\##(name)", "author": "Ada Moreau", \##(font.map { "\"font\": \"\($0)\", " } ?? "")"light": {"page": "#F6F8F9", "text": "#1B2F3A", "accent": "\##(accent)"}, \##(Self.dark)}"##.utf8)
    }
    private let kept=UserDefaults.standard
    override func setUp() async throws { try await clear() }
    override func tearDown() async throws { try await clear() }
    private func clear() async throws {
        Colors.shared.choose(PhoneFont.system[0]);Colors.shared.choose(.plain)
        try? FileManager.default.removeItem(at:PhoneTheme.yoursFolder)
        for key in [Colors.fontKey,Colors.fontWinsKey,Colors.monoKey,Colors.themeKey] { kept.removeObject(forKey:key) }
    }
    private func add(_ data:Data) throws { try Colors.shared.add(PhoneTheme.arrival(data)) }

    func testAThemeIsKeptOnlyOnceAddedThenReplacedThenDeleted() throws {
        let arrival=try PhoneTheme.arrival(file())
        XCTAssertEqual(arrival.theme.name,"Harbor");XCTAssertEqual(arrival.theme.author,"Ada Moreau");XCTAssertFalse(arrival.replaces)
        XCTAssertTrue(PhoneTheme.yours.isEmpty,"Nothing is kept before Add");XCTAssertEqual(Colors.shared.theme,.plain)
        try Colors.shared.add(arrival)
        XCTAssertEqual(PhoneTheme.yours.map(\.name),["Harbor"]);XCTAssertEqual(Colors.shared.theme,PhoneTheme.yours[0]);XCTAssertTrue(Colors.shared.theme.isYours)
        XCTAssertEqual(PhoneTheme.named(try XCTUnwrap(kept.string(forKey:"Theme"))),PhoneTheme.yours[0],"As the next launch reads it")
        let second=try PhoneTheme.arrival(file("harbor",font:nil,accent:"#884422"));XCTAssertTrue(second.replaces)
        try Colors.shared.add(second)
        XCTAssertEqual(PhoneTheme.yours.map(\.name),["harbor"]);XCTAssertEqual(Theme.theme?.light?.accent.hex,"#884422","The note has the new colors at once")
        XCTAssertEqual(try PhoneTheme.arrival(file("Gruvbox")).theme.name,"Gruvbox 2","The name of one in the app");XCTAssertEqual(try PhoneTheme.arrival(file("plain")).theme.name,"plain 2")
        try Colors.shared.delete(Colors.shared.theme)
        XCTAssertTrue(PhoneTheme.yours.isEmpty);XCTAssertEqual(Colors.shared.theme,.plain);XCTAssertNil(Theme.theme);XCTAssertEqual(kept.string(forKey:"Theme"),"")
    }
    func testDeletingAThemeThatIsNotOnChangesNothingElse() throws {
        try add(file());Colors.shared.choose(.named("gruvbox"))
        try Colors.shared.delete(PhoneTheme.yours[0]);XCTAssertEqual(Colors.shared.theme.name,"Gruvbox");XCTAssertTrue(PhoneTheme.yours.isEmpty)
    }
    func testAFontFollowsItsThemeAndOneThatIsPickedWins() throws {
        let colors=Colors.shared,mono=PhoneFont.system[1]
        XCTAssertEqual(PhoneFont.system.map(\.name),["System Sans","System Mono","System Serif","System Rounded"])
        colors.choose(mono);XCTAssertEqual(Theme.face,.mono)
        try add(file());XCTAssertEqual(Theme.face,.serif)
        colors.choose(.named("gruvbox"));XCTAssertEqual(Theme.face,.mono,"A theme without one brings yours back")
        let harbor=PhoneTheme.yours[0]
        colors.choose(harbor);colors.choose(PhoneFont.system[3]);XCTAssertEqual(Theme.face,.rounded)
        colors.choose(harbor);XCTAssertEqual(Theme.face,.rounded,"A tap on the theme that is on picks nothing")
        XCTAssertEqual(Colors.keptFonts(harbor).shown.name,"System Rounded","As the next launch reads it")
        colors.choose(.plain);colors.choose(harbor);XCTAssertEqual(Theme.face,.serif)
        XCTAssertEqual(Colors.keptFonts(harbor).shown.name,"System Serif")
        try colors.delete(harbor);XCTAssertEqual(Theme.face,.rounded)
    }
    func testTheFontChosenBeforeThereWereFourIsKept() {
        for key in [Colors.fontKey,Colors.fontWinsKey] { kept.removeObject(forKey:key) }
        XCTAssertEqual(Colors.keptFonts(.plain).shown.name,"System Sans")
        kept.set(true,forKey:"TextMono");XCTAssertEqual(Colors.keptFonts(.plain).shown.name,"System Mono")
        Colors.shared.choose(PhoneFont.system[2]);XCTAssertEqual(Colors.keptFonts(.plain).shown.name,"System Serif")
    }
    func testAFamilyIsShownWhenThisIPhoneHasItAndItHasLetters() throws {
        try add(file("A",font:"Georgia"));XCTAssertEqual(Theme.face,.family("Georgia"));XCTAssertEqual(Theme.font.familyName,"Georgia")
        for other in ["Source Serif 4","Apple Color Emoji","Zapf Dingbats"] {
            try add(file("B",font:other));XCTAssertEqual(Theme.face,.sans,other);XCTAssertEqual(Colors.shared.theme.name,"B","The colors apply")
        }
    }
    func testAFamilyWithoutABoldOrAnItalicHasBoth() {
        for (face,bold,italic) in [(Theme.Face.sans,true,true),(.mono,true,true),(.serif,true,true),(.rounded,true,false),(.family("Georgia"),true,true),(.family("Menlo"),true,true),(.family("Zapfino"),false,false)] {
            func cut(_ b:Bool,_ i:Bool) -> (font:UIFont,added:[NSAttributedString.Key:Any]) { Theme.cut(face,17,bold:b,italic:i) }
            XCTAssertTrue(cut(false,false).added.isEmpty)
            XCTAssertEqual(cut(true,false).font != cut(false,false).font,bold,"\(face)");XCTAssertEqual(cut(true,false).added[.strokeWidth] == nil,bold,"\(face)")
            XCTAssertEqual(cut(false,true).font != cut(false,false).font,italic,"\(face)");XCTAssertEqual(cut(false,true).added[.obliqueness] == nil,italic,"\(face)")
            XCTAssertEqual(cut(true,true).font.familyName,cut(false,false).font.familyName,"\(face)")
        }
    }
    func testOnlyALinkToAThemeIsOneAndItCarriesTheFile() throws {
        XCTAssertEqual(PhoneTheme.data(in:try XCTUnwrap(ThemeFile.link(to:file()))),file())
        for other in ["plainmac://open?file=e30","plainmac://theme","https://plainmac.com/themes"] { XCTAssertNil(PhoneTheme.data(in:URL(string:other)!),other) }
        XCTAssertThrowsError(try PhoneTheme.arrival(Data("{\"name\": \"Harbor\", \"dark\": {\"page\": \"#14232B\", \"accent\": \"#7FC1DB\"}}".utf8))) {
            XCTAssertEqual(PhoneTheme.problem($0).theme,"Harbor");XCTAssertEqual(PhoneTheme.problem($0).words,"Its dark side has no text color.")
        }
    }
}
