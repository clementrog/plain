import XCTest

@MainActor
final class PhoneJourneys:XCTestCase {
    private func app(_ screen:String) -> XCUIApplication {
        let app=XCUIApplication()
        app.launchEnvironment["PLAIN_TEST_SCREEN"]=screen
        app.launchEnvironment["PLAIN_TEST_BRIDGE_PATH"]=ProcessInfo.processInfo.environment["PLAIN_FIXTURE_PATH"]
        app.launchEnvironment["PLAIN_LOOPBACK_TEST_LOGIN"]="owner@example.test"
        return app
    }
    private func shot(_ app:XCUIApplication,_ name:String) {
        let attachment=XCTAttachment(screenshot:app.screenshot());attachment.name=name;attachment.lifetime = .keepAlways;add(attachment)
    }
    func testSelectionFormattingAndNoteSheet() throws {
        let app=app("reading");app.launch();defer { app.terminate() }
        let editor=app.textViews["document-editor"];XCTAssertTrue(editor.waitForExistence(timeout:10))
        let offline=app.staticTexts.matching(NSPredicate(format:"label BEGINSWITH %@","Offline")).firstMatch
        XCTAssertTrue(offline.waitForNonExistence(timeout:10))
        let word=editor.coordinate(withNormalizedOffset:CGVector(dx:0,dy:0)).withOffset(CGVector(dx:240,dy:62))
        word.doubleTap()
        XCTAssertTrue(app.buttons["Bold"].waitForExistence(timeout:3))
        XCTAssertTrue(app.menuItems["Copy"].waitForExistence(timeout:3))
        // Waiting for another UI query must not collapse UIKit's selected word.
        XCTAssertTrue(app.buttons["Note"].exists)
        app.buttons["Note"].tap()
        let field=app.textFields["note-input"];XCTAssertTrue(field.waitForExistence(timeout:3))
        field.typeText("check this")
        app.buttons["Add"].tap()
        XCTAssertTrue(field.waitForNonExistence(timeout:3))
        XCTAssertTrue((editor.value as? String)?.contains("<!-- note: check this -->") == true)
        XCTAssertTrue(app.buttons["Save"].exists)
    }
    func testLongPressSelectionSurvives() throws {
        let app=app("reading");app.launch();defer { app.terminate() }
        let editor=app.textViews["document-editor"];XCTAssertTrue(editor.waitForExistence(timeout:10))
        let point=editor.coordinate(withNormalizedOffset:CGVector(dx:0,dy:0)).withOffset(CGVector(dx:240,dy:62))
        point.doubleTap()
        XCTAssertTrue(app.buttons["Bold"].waitForExistence(timeout:3))
        point.press(forDuration:1.2)
        // A held selection must keep its handles and the selection toolbar.

        XCTAssertTrue(app.buttons["Bold"].waitForExistence(timeout:3))
        XCTAssertTrue(app.buttons["Note"].exists)
    }
    func testTaskTapStillTicks() throws {
        let app=app("reading");app.launch();defer { app.terminate() }
        let editor=app.textViews["document-editor"];XCTAssertTrue(editor.waitForExistence(timeout:10))
        let offline=app.staticTexts.matching(NSPredicate(format:"label BEGINSWITH %@","Offline")).firstMatch
        XCTAssertTrue(offline.waitForNonExistence(timeout:10))
        editor.coordinate(withNormalizedOffset:CGVector(dx:0,dy:0)).withOffset(CGVector(dx:28,dy:288)).tap()
        XCTAssertTrue((editor.value as? String)?.contains("- [x] Write the release notes") == true)
    }
    func testLinkTapStillOpens() throws {
        let app=app("reading");app.launch();defer { app.terminate() }
        let editor=app.textViews["document-editor"];XCTAssertTrue(editor.waitForExistence(timeout:10))
        editor.coordinate(withNormalizedOffset:CGVector(dx:0,dy:0)).withOffset(CGVector(dx:100,dy:88)).tap()
        XCTAssertTrue(app.staticTexts["launch-notes.md"].waitForExistence(timeout:5))
    }
    func testNoteMarkTapOpensEditingSheet() throws {
        let app=app("reading");app.launch();defer { app.terminate() }
        let editor=app.textViews["document-editor"];XCTAssertTrue(editor.waitForExistence(timeout:10))
        editor.coordinate(withNormalizedOffset:CGVector(dx:0,dy:0)).withOffset(CGVector(dx:325,dy:62)).tap()
        let field=app.textFields["note-input"];XCTAssertTrue(field.waitForExistence(timeout:3))
        XCTAssertEqual(field.value as? String,"Shorter: one sentence is enough")
        XCTAssertTrue(app.buttons["Delete Note"].exists)
        field.typeText(String(repeating:XCUIKeyboardKey.delete.rawValue,count:"Shorter: one sentence is enough".count)+"Revised\n")
        XCTAssertTrue(field.waitForNonExistence(timeout:3))
        XCTAssertTrue((editor.value as? String)?.contains("<!-- note: Revised -->") == true)
        editor.coordinate(withNormalizedOffset:CGVector(dx:0,dy:0)).withOffset(CGVector(dx:325,dy:62)).tap()
        XCTAssertTrue(app.buttons["Delete Note"].waitForExistence(timeout:3))
        app.buttons["Delete Note"].tap()
        XCTAssertTrue(field.waitForNonExistence(timeout:3))
        XCTAssertFalse((editor.value as? String)?.contains("<!-- note: Revised -->") == true)
    }
    func testScreenshots() throws {
        XCTAssertNotNil(ProcessInfo.processInfo.environment["PLAIN_FIXTURE_PATH"],"Run ios/bin/shots with its bridge harness")
        for screen in ["recents","reading","dark","editing","editing-dark","contents","unsaved","offline","scrolled","note","note-dark","note-sheet","note-sheet-dark"] {
            let app=app(screen.hasSuffix("-dark") ? "dark" : screen);if screen == "dark" || screen.hasSuffix("-dark") { app.launchArguments=["-AppleInterfaceStyle","Dark"] };app.launch()
            if screen == "recents" { XCTAssertTrue(app.textFields["Search"].waitForExistence(timeout:10)) }
            else {
                let editor=app.textViews["document-editor"];XCTAssertTrue(editor.waitForExistence(timeout:10))
                if screen != "offline" {
                    let offline=app.staticTexts.matching(NSPredicate(format:"label BEGINSWITH %@","Offline")).firstMatch
                    XCTAssertTrue(offline.waitForNonExistence(timeout:10),"Capture the verified document, not its temporary read-only cache")
                }
                if screen == "editing" || screen == "editing-dark" || screen == "unsaved" {
                    editor.coordinate(withNormalizedOffset:CGVector(dx:0,dy:0)).withOffset(CGVector(dx:165,dy:254)).tap()
                    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout:3))
                    editor.typeText(" ")
                }
                if screen.hasPrefix("note") {
                    let word=editor.coordinate(withNormalizedOffset:CGVector(dx:0,dy:0)).withOffset(CGVector(dx:240,dy:62))
                    word.doubleTap()
                    XCTAssertTrue(app.buttons["Bold"].waitForExistence(timeout:3))
                    if screen.hasPrefix("note-sheet") {
                        app.buttons["Note"].tap()
                        let field=app.textFields["note-input"];XCTAssertTrue(field.waitForExistence(timeout:3));field.typeText("Shorter: one sentence is enough")
                    }
                }
                if screen == "contents" { app.buttons["Contents"].tap();XCTAssertTrue(app.navigationBars["Contents"].waitForExistence(timeout:3)) }
                if screen == "unsaved" { app.buttons["Recents"].tap();XCTAssertTrue(app.buttons["Don't Save"].waitForExistence(timeout:3)) }
                if screen == "scrolled" {
                    let start=editor.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.75))
                    start.press(forDuration:0.01,thenDragTo:start.withOffset(CGVector(dx:0,dy:-206)),withVelocity:.slow,thenHoldForDuration:0.3)
                }
            }
            shot(app,screen);app.terminate()
        }
    }
}
