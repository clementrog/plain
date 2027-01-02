import XCTest

/// Themes someone sent. Harbor, Fern and their makers are invented.
@MainActor
class OwnThemeCase:SettingsCase {
    func theme(_ name:String="Harbor",by author:String="Ada Moreau",font:String?=nil,page:String="#F6F8F9") -> String {
        ##"{"name": "\##(name)", "author": "\##(author)", \##(font.map { "\"font\": \"\($0)\", " } ?? "")"light": {"page": "\##(page)", "panel": "#E8EDF1", "text": "#1B2F3A", "muted": "#5A6B75", "accent": "#2F6F8A", "note": "#E9B558", "added": "#3F9A6B"}, "dark": {"page": "#14232B", "panel": "#1C2E38", "text": "#DDE8EC", "muted": "#8FA3AD", "accent": "#7FC1DB", "note": "#E9B558", "added": "#3F9A6B"}}"##
    }
    /// Opened by iOS, as a tap in Files or in Safari: not handed to the app by hand.
    func open(_ text:String,asLink:Bool,_ file:String="Harbor.plaintheme") throws {
        if asLink {
            let code=Data(text.utf8).base64EncodedString().replacingOccurrences(of:"+",with:"-").replacingOccurrences(of:"/",with:"_").replacingOccurrences(of:"=",with:"")
            XCUIDevice.shared.system.open(try XCTUnwrap(URL(string:"plainmac://theme?file="+code)))
        } else {
            let url=FileManager.default.temporaryDirectory.appending(path:file);try Data(text.utf8).write(to:url)
            XCUIDevice.shared.system.open(url)
        }
    }
    /// The list draws only the rows on screen.
    func reveal(_ element:XCUIElement,in app:XCUIApplication) { for _ in 0..<8 where !(element.exists && element.isHittable) { app.swipeUp() } }
}

@MainActor
final class OwnThemeJourneys:OwnThemeCase {
    func testAFileIsAddedOverAnUnsavedNoteThatStaysAsItIs() throws {
        let first=app(macs:nil,screen:"reading");first.launch()
        let editor=first.textViews["document-editor"];XCTAssertTrue(editor.waitForExistence(timeout:10))
        XCTAssertTrue(first.staticTexts.matching(NSPredicate(format:"label BEGINSWITH %@","Read-only:")).firstMatch.waitForNonExistence(timeout:10))
        editor.coordinate(withNormalizedOffset:.zero).withOffset(CGVector(dx:150,dy:100)).tap();XCTAssertTrue(first.buttons["Indent"].waitForExistence(timeout:5));editor.typeText("unsaved ")
        let text=try XCTUnwrap(editor.value as? String);XCTAssertTrue(text.contains("unsaved "))
        try open(theme(font:"System Serif"),asLink:false)
        XCTAssertTrue(first.staticTexts["Add the theme Harbor?"].waitForExistence(timeout:10));XCTAssertTrue(first.staticTexts["Made by Ada Moreau"].exists)
        shot(first,"own-sheet-over-note")
        first.buttons["Cancel"].tap();XCTAssertTrue(first.staticTexts["Add the theme Harbor?"].waitForNonExistence(timeout:5))
        eventually("#FFFFFF",first,"As it was",at:0.25);XCTAssertEqual(editor.value as? String,text)
        try open(theme(font:"System Serif"),asLink:false);XCTAssertTrue(first.buttons["Add"].waitForExistence(timeout:10));first.buttons["Add"].tap()
        eventually("#F6F8F9",first,"Added and on",at:0.25)
        XCTAssertEqual(editor.value as? String,text);XCTAssertTrue(first.buttons["Save"].exists,"Still to save")
        shot(first,"own-note")
        first.terminate()
        let second=app(macs:nil,screen:"reading");second.launchEnvironment["PLAIN_TEST_KEPT"]="1";second.launch();defer { second.terminate() }
        XCTAssertTrue(second.textViews["document-editor"].waitForExistence(timeout:10));eventually("#F6F8F9",second,"Kept after the app closes")
        second.buttons["More"].tap();second.buttons["Settings"].tap()
        let font=row("Font",in:second);XCTAssertTrue(font.waitForExistence(timeout:5));XCTAssertTrue(font.label.contains("System Serif"),font.label)
        XCTAssertTrue(row("Theme",in:second).label.contains("Harbor"))
    }
    func testALinkIsAddedOverTheThemePageThenReplacedThenDeletedAndAFontThatWasPickedIsKept() throws {
        let first=app();openSettings(first);row("Theme",in:first).tap();XCTAssertTrue(first.navigationBars["Theme"].waitForExistence(timeout:5))
        try open(theme(font:"System Serif"),asLink:true)
        XCTAssertTrue(first.buttons["Add"].waitForExistence(timeout:10));first.buttons["Add"].tap()
        XCTAssertTrue(first.buttons["Add"].waitForNonExistence(timeout:5));XCTAssertEqual(first.descendants(matching:.any)["ThemeSample"].firstMatch.label,"A note in Harbor","On the page that was open")
        reveal(row("Add from Files",in:first),in:first);XCTAssertTrue(first.buttons["Harbor"].isSelected);XCTAssertTrue(row("Browse Themes",in:first).exists)
        try open(theme(by:"Someone Else",page:"#F0E6D8"),asLink:true)
        XCTAssertTrue(first.staticTexts["Replace your theme Harbor?"].waitForExistence(timeout:10));first.buttons["Replace"].tap()
        XCTAssertTrue(first.buttons["Replace"].waitForNonExistence(timeout:5));XCTAssertEqual(first.buttons.matching(identifier:"Harbor").count,1)
        first.navigationBars.buttons.firstMatch.tap();row("Font",in:first).tap()
        first.buttons["System Rounded"].tap();XCTAssertTrue(first.buttons["System Rounded"].isSelected)
        first.terminate()
        let second=app();second.launchEnvironment["PLAIN_TEST_KEPT"]="1";openSettings(second);defer { second.terminate() }
        XCTAssertTrue(row("Font",in:second).label.contains("System Rounded"),"Kept after the app closes")
        row("Theme",in:second).tap();XCTAssertTrue(second.navigationBars["Theme"].waitForExistence(timeout:5));reveal(second.buttons["Harbor"],in:second)
        second.buttons["Harbor"].swipeLeft();second.buttons["Delete"].tap()
        XCTAssertTrue(second.buttons["Harbor"].waitForNonExistence(timeout:5));XCTAssertEqual(second.descendants(matching:.any)["ThemeSample"].firstMatch.label,"A note in Plain")
    }
    func testAThemeWithAProblemSaysItAndOtherLinksDoNothing() throws {
        let app=app(screen:"recents");app.launch();defer { app.terminate() };XCTAssertTrue(app.textFields["Search"].waitForExistence(timeout:10))
        try open(##"{"name": "Harbor", "dark": {"page": "#14232B", "accent": "#7FC1DB"}}"##,asLink:false)
        let alert=app.alerts["Harbor can’t be added"];XCTAssertTrue(alert.waitForExistence(timeout:10));XCTAssertTrue(alert.staticTexts["Its dark side has no text color."].exists)
        shot(app,"own-problem");alert.buttons["OK"].tap()
        try open("hello",asLink:true);XCTAssertTrue(app.alerts["This theme can’t be added"].waitForExistence(timeout:10));app.alerts.buttons["OK"].tap()
        XCUIDevice.shared.system.open(URL(string:"plainmac://open?file=e30")!);sleep(1)
        XCTAssertFalse(app.alerts.firstMatch.exists);XCTAssertTrue(app.textFields["Search"].exists)
    }
}

/// Pictures to put beside the drawings. bin/build leaves them out: run them with -only-testing:PlainPhoneUITests/OwnThemePictures.
@MainActor
final class OwnThemePictures:OwnThemeCase {
    private static let largest=["-UIPreferredContentSizeCategoryName","UICTContentSizeCategoryAccessibilityXXXL"]
    private func run(_ screen:String="recents",dark:Bool=false,_ arguments:[String]=[],_ body:(XCUIApplication,String) throws->Void) rethrows {
        let app=app(macs:screen == "recents" ? "M5 Max|7495|\(Self.token)" : nil,screen:screen+(dark ? "-dark" : ""),arguments:arguments);app.launch()
        XCTAssertTrue((screen == "recents" ? app.textFields["Search"] : app.textViews["document-editor"]).waitForExistence(timeout:10))
        try body(app,(dark ? "-dark" : "")+(arguments.isEmpty ? "" : "-largest"));app.terminate()
    }
    private func sheet(_ app:XCUIApplication,_ name:String) { XCTAssertTrue(app.buttons["Cancel"].waitForExistence(timeout:10));sleep(1);shot(app,name) }
    func testSheet() throws {
        for dark in [false,true] { try run(dark:dark) { app,name in
            try open(theme(font:"System Serif"),asLink:true);sheet(app,"own-sheet"+name)
            try open(theme("Fern",by:"Theo Lind"),asLink:true);sleep(1);sheet(app,"own-sheet-no-font"+name)
            try open(theme("A theme with a really quite long name ab",by:"Maximiliana Wolfeschlegelsteinhausenberger-Montgomery Junior",font:"Menlo"),asLink:true);sleep(1);sheet(app,"own-sheet-long"+name)
            try open(##"{"name": "Night Only", "dark": {"page": "#14232B", "text": "#DDE8EC", "accent": "#7FC1DB"}}"##,asLink:true);sleep(1);sheet(app,"own-sheet-one-side"+name)
        } }
    }
    func testSheetLargest() throws {
        for dark in [false,true] { try run(dark:dark,Self.largest) { app,name in
            try open(theme(font:"System Serif"),asLink:true);sheet(app,"own-sheet"+name);app.swipeUp();sleep(1);shot(app,"own-sheet"+name+"-2")
            app.buttons["Add"].tap();sleep(1);try open(theme(),asLink:true);sheet(app,"own-replace"+name)
        } }
    }
    private func pages(dark:Bool,_ arguments:[String]=[]) throws {
        try run(dark:dark,arguments) { app,name in
            try open(theme(font:"System Serif"),asLink:true);app.buttons["Add"].waitForExistence(timeout:10) ? app.buttons["Add"].tap() : ();sleep(1)
            app.buttons["Settings"].tap();XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout:5));sleep(1);shot(app,"own-settings"+name)
            row("Font",in:app).tap();sleep(1);shot(app,"own-font"+name);app.navigationBars.buttons.firstMatch.tap();sleep(1)
            reveal(row("Theme",in:app),in:app);row("Theme",in:app).tap();sleep(1);shot(app,"own-theme"+name)
            reveal(row("Add from Files",in:app),in:app);sleep(1);shot(app,"own-theme"+name+"-2")
            app.buttons["Harbor"].swipeLeft();sleep(1);shot(app,"own-theme-swiped"+name)
        }
    }
    func testPages() throws { try pages(dark:false);try pages(dark:true) }
    func testPagesLargest() throws { try pages(dark:false,Self.largest) }
    func testPlainPages() {
        run { app,_ in
            app.buttons["Settings"].tap();XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout:5));sleep(1);shot(app,"own-plain-settings")
            row("Font",in:app).tap();sleep(1);shot(app,"own-plain-font")
        }
    }
    func testNotes() throws {
        for (font,dark) in [("System Serif",false),("System Serif",true),("System Rounded",false),("Georgia",false),("Menlo",false),("Zapfino",false)] { try run("reading",dark:dark) { app,name in
            try open(theme(font:font),asLink:true);XCTAssertTrue(app.buttons["Add"].waitForExistence(timeout:10));app.buttons["Add"].tap();sleep(2)
            shot(app,"own-note-"+font.replacingOccurrences(of:" ",with:"")+name)
        } }
    }
}
