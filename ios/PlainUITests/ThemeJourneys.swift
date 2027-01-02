import XCTest

@MainActor
final class ThemeJourneys:SettingsCase {
    func testAThemeAndDarkColorTheOpenNoteAtOnceAndAreKept() {
        let first=app(macs:nil,screen:"reading");first.launch()
        let editor=first.textViews["document-editor"];XCTAssertTrue(editor.waitForExistence(timeout:10))
        let text=editor.value as? String
        eventually("#FFFFFF",first,"Plain and the iPhone's own light to begin with")
        first.buttons["More"].tap();first.buttons["Settings"].tap()
        let theme=row("Theme",in:first);XCTAssertTrue(theme.waitForExistence(timeout:5));XCTAssertTrue(theme.label.contains("Plain"),theme.label)
        XCTAssertTrue(first.buttons["Automatic"].isSelected)
        theme.tap()
        let plain=first.buttons["Plain"],tokyo=first.buttons["Tokyo Night"];XCTAssertTrue(tokyo.waitForExistence(timeout:5))
        XCTAssertTrue(plain.isSelected);XCTAssertFalse(tokyo.isSelected)
        tokyo.tap()
        XCTAssertTrue(first.navigationBars["Theme"].exists,"A tap stays on the page")
        XCTAssertTrue(tokyo.isSelected);XCTAssertFalse(plain.isSelected)
        XCTAssertEqual(first.descendants(matching:.any)["ThemeSample"].firstMatch.label,"A note in Tokyo Night")
        eventually("#E1E2E7",first,"Settings has the theme's colors at once")
        first.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(first.buttons["Dark"].waitForExistence(timeout:5));first.buttons["Dark"].tap()
        eventually("#1A1B26",first,"Dark at once, in the open Settings")
        first.buttons["Close"].firstMatch.tap();XCTAssertTrue(first.buttons["More"].waitForExistence(timeout:5))
        eventually("#1A1B26",first,"The note")
        XCTAssertEqual(editor.value as? String,text);XCTAssertFalse(first.buttons["Save"].exists,"A change of look is no edit")
        first.terminate()
        let second=app(macs:nil,screen:"reading");second.launchEnvironment["PLAIN_TEST_KEPT"]="1";second.launch();defer { second.terminate() }
        XCTAssertTrue(second.textViews["document-editor"].waitForExistence(timeout:10));eventually("#1A1B26",second,"Kept after the app closes")
        second.buttons["More"].tap();second.buttons["Settings"].tap();XCTAssertTrue(second.buttons["Dark"].waitForExistence(timeout:5))
        XCTAssertTrue(second.buttons["Dark"].isSelected);XCTAssertTrue(row("Theme",in:second).label.contains("Tokyo Night"))
        // And back to the iPhone's own.
        second.buttons["Automatic"].tap();eventually("#E1E2E7",second,"As the iPhone is again")
    }
}

/// Pictures of what a theme colors. bin/build leaves them out: run them with -only-testing:PlainPhoneUITests/ThemePictures.
/// PLAIN_LOOKS says which, as "Theme|Appearance" with commas: none is Plain, light and dark.
@MainActor
final class ThemePictures:SettingsCase {
    private var looks:[(theme:String,dark:Bool)] {
        (ProcessInfo.processInfo.environment["PLAIN_LOOKS"] ?? "|light,|dark").split(separator:",").map {
            let parts=$0.components(separatedBy:"|");return (parts[0],parts[1] == "dark")
        }
    }
    private func each(_ screen:String,macs:String?=nil,arguments:[String]=[],_ body:(XCUIApplication,String)->Void) {
        for look in looks {
            let app=app(macs:macs,screen:screen+(look.dark ? "-dark" : ""))
            if !look.theme.isEmpty { app.launchArguments=["-Theme",look.theme] };app.launchArguments += arguments
            app.launch()
            body(app,(look.theme.isEmpty ? "plain" : look.theme)+(look.dark ? "-dark-" : "-light-"))
            app.terminate()
        }
    }
    private func open(_ app:XCUIApplication) -> XCUIElement {
        let editor=app.textViews["document-editor"];XCTAssertTrue(editor.waitForExistence(timeout:10))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format:"label BEGINSWITH %@","Read-only:")).firstMatch.waitForNonExistence(timeout:10))
        return editor
    }
    private func at(_ x:CGFloat,_ y:CGFloat,in editor:XCUIElement) -> XCUICoordinate { editor.coordinate(withNormalizedOffset:.zero).withOffset(CGVector(dx:x,dy:y)) }
    func testNote() {
        each("reading") { app,name in
            let editor=open(app);sleep(1);shot(app,name+"note")
            app.buttons["Contents"].tap();_=app.navigationBars["Contents"].waitForExistence(timeout:3);sleep(1);shot(app,name+"contents")
            app.buttons["Schedule"].tap();sleep(1);shot(app,name+"code-and-table")
            at(150,100,in:editor).tap();_=app.buttons["Indent"].waitForExistence(timeout:3);editor.typeText("x");sleep(1);shot(app,name+"editing")
        }
    }
    /// The theme chosen with the keyboard up, from Plain's own.
    func testChangeWhileTyping() {
        for look in looks where !look.theme.isEmpty {
            let app=app(macs:nil,screen:"reading"+(look.dark ? "-dark" : "")),name=look.theme+(look.dark ? "-dark-" : "-light-");app.launch()
            let editor=open(app);at(150,100,in:editor).tap();XCTAssertTrue(app.buttons["Indent"].waitForExistence(timeout:5));editor.typeText("x")
            app.buttons["More"].tap();app.buttons["Settings"].tap();row("Theme",in:app).tap()
            let row=app.buttons.matching(NSPredicate(format:"label ==[cd] %@",look.theme.replacingOccurrences(of:"-",with:" "))).firstMatch;XCTAssertTrue(row.waitForExistence(timeout:5));row.tap()
            app.navigationBars.buttons.firstMatch.tap();app.buttons["Close"].firstMatch.tap();sleep(1);shot(app,name+"changed")
            if !app.buttons["Indent"].exists { at(150,100,in:editor).tap() };XCTAssertTrue(app.buttons["Indent"].waitForExistence(timeout:5));editor.typeText("y");sleep(1);shot(app,name+"typing-again")
            app.terminate()
        }
    }
    func testCard() {
        each("reading") { app,name in
            at(325,62,in:open(app)).tap();_=app.textFields["note-input"].waitForExistence(timeout:3);sleep(1);shot(app,name+"note-card")
        }
    }
    func testConflict() { each("conflict") { app,name in _=open(app);sleep(1);shot(app,name+"conflict") } }
    func testEmbeds() {
        each("embeds") { app,name in
            let editor=open(app);_=app.descendants(matching:.any).matching(identifier:"embed-picture").firstMatch.waitForExistence(timeout:10);sleep(1)
            at(200,500,in:editor).press(forDuration:0.02,thenDragTo:at(200,0,in:editor),withVelocity:.slow,thenHoldForDuration:0.4);sleep(2);shot(app,name+"embeds")
        }
    }
    func testRecents() {
        each("recents") { app,name in
            let search=app.textFields["Search"];XCTAssertTrue(search.waitForExistence(timeout:10));sleep(1);shot(app,name+"recents")
            search.tap();search.typeText("zzzz");sleep(1);shot(app,name+"nothing-found")
        }
    }
    func testSettings() {
        each("recents",macs:"M5 Max|7495|\(Self.token),MacBook Air|7499|\(Self.token)") { app,name in
            app.buttons["Settings"].tap();XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout:5))
            _=app.staticTexts["Not reachable"].waitForExistence(timeout:5);sleep(1);shot(app,name+"settings")
            if row("Theme",in:app).exists { row("Theme",in:app).tap();sleep(1);shot(app,name+"theme");app.navigationBars.buttons.firstMatch.tap();sleep(1) }
            row("MacBook Air",in:app).tap();sees("Try Again",in:app);sleep(1);shot(app,name+"mac")
            app.navigationBars.buttons.firstMatch.tap();sleep(1)
            let add=row("Add a Mac",in:app);for _ in 0..<3 where !add.isHittable { app.swipeUp() }
            add.tap();sees("Plain can't use the camera",in:app);sleep(1);shot(app,name+"camera")
            app.buttons["Type the Code Instead"].tap();sleep(1);shot(app,name+"type-the-code")
        }
    }
    /// The Theme page and Settings with the largest letters, and what VoiceOver says on the page.
    func testLargestText() {
        each("recents",arguments:["-UIPreferredContentSizeCategoryName","UICTContentSizeCategoryAccessibilityXXXL"]) { app,name in
            app.buttons["Settings"].tap();_=app.navigationBars["Settings"].waitForExistence(timeout:5)
            for _ in 0..<6 where !(row("Theme",in:app).exists && row("Theme",in:app).isHittable) { app.swipeUp() }
            sleep(1);shot(app,name+"largest-settings");row("Theme",in:app).tap();sleep(1);shot(app,name+"largest-theme")
            app.swipeUp();sleep(1);shot(app,name+"largest-theme-2")
        }
        each("recents") { app,name in
            app.buttons["Settings"].tap();_=app.navigationBars["Settings"].waitForExistence(timeout:5);row("Theme",in:app).tap();sleep(1)
            for item in app.collectionViews.firstMatch.descendants(matching:.any).allElementsBoundByAccessibilityElement where !item.label.isEmpty { print("SAYS",item.elementType.rawValue,item.label,item.isSelected) }
            try? app.performAccessibilityAudit(for:[.contrast,.elementDetection,.hitRegion,.sufficientElementDescription,.trait,.textClipped]) { print("AUDIT",$0.compactDescription,$0.element?.label ?? "");return true }
        }
    }
    /// What stays iOS's: its dialogs, its menus and its list of files.
    func testSystem() {
        each("reading") { app,name in
            let editor=open(app);at(150,120,in:editor).tap();_=app.buttons["Indent"].waitForExistence(timeout:3);editor.typeText("x")
            app.buttons["Recents"].tap();_=app.alerts.firstMatch.waitForExistence(timeout:3);sleep(1);shot(app,name+"save-question")
            app.alerts.buttons["Don't Save"].tap();sleep(1)
            app.buttons["Open from Files"].firstMatch.tap();sleep(3);shot(app,name+"files")
        }
        each("reading") { app,name in
            _=open(app);app.buttons["More"].tap();sleep(1);shot(app,name+"more")
            app.buttons["Share"].tap();sleep(1);shot(app,name+"share")
        }
    }
    func testOffline() { each("offline") { app,name in _=app.textViews["document-editor"].waitForExistence(timeout:10);sleep(1);shot(app,name+"offline") } }
}
