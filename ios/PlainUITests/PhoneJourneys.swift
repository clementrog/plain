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
    private func tapEditAction(_ title:String,in app:XCUIApplication) {
        let action=app.menuItems[title]
        for _ in 0..<4 {
            if action.exists && action.isHittable { action.tap();return }
            let next=app.buttons["Next"]
            if next.exists { next.tap() } else { break }
        }
        XCTAssertTrue(action.waitForExistence(timeout:3));action.tap()
    }
    func testNoteButtonAddsSelectedWordNoteAndMarksDirty() throws {
        try addSelectedNote(screen:"reading",saveInPlace:false)
    }
    func testFilesNoteButtonAddsAndSavesInPlace() throws {
        try addSelectedNote(screen:"files",saveInPlace:true)
    }
    private func addSelectedNote(screen:String,saveInPlace:Bool) throws {
        let app=app(screen);app.launch();defer { app.terminate() }
        let editor=app.textViews["document-editor"];XCTAssertTrue(editor.waitForExistence(timeout:10))
        let offline=app.staticTexts.matching(NSPredicate(format:"label BEGINSWITH %@ OR label BEGINSWITH %@","Offline","Read-only:")).firstMatch
        XCTAssertTrue(offline.waitForNonExistence(timeout:10))
        let original=try XCTUnwrap(editor.value as? String)
        let word=editor.coordinate(withNormalizedOffset:CGVector(dx:0,dy:0)).withOffset(CGVector(dx:240,dy:62))
        word.doubleTap()
        tapEditAction("Add Note",in:app)
        let field=app.textFields["note-input"];XCTAssertTrue(field.waitForExistence(timeout:3))
        field.typeText("check this")
        app.buttons["Add"].tap()
        XCTAssertTrue(field.waitForNonExistence(timeout:3))
        let changed=try XCTUnwrap(editor.value as? String)
        XCTAssertTrue(changed.contains("few<!-- note: check this -->"),"The menu notes the selected word")
        XCTAssertEqual(changed.replacingOccurrences(of:"<!-- note: check this -->",with:""),original)
        XCTAssertTrue(app.buttons["Save"].exists)
        XCTAssertTrue(app.buttons["Save"].isEnabled)
        if saveInPlace {
            app.buttons["Save"].tap()
            XCTAssertTrue(app.buttons["Save"].waitForNonExistence(timeout:5))
            app.buttons["Recents"].tap()
            let recent=app.buttons.matching(NSPredicate(format:"label BEGINSWITH %@","files-note.md")).firstMatch
            XCTAssertTrue(recent.waitForExistence(timeout:5));recent.tap()
            XCTAssertTrue(editor.waitForExistence(timeout:5))
            XCTAssertEqual(editor.value as? String,changed)
        }
    }
    func testFingerSwipesScrollWithoutActivatingText() throws {
        // Coordinates are the same fixture targets protected by the tap journeys below.
        for (name,x,y,keyboard) in [("body",240.0,180.0,false),("link",100,88,false),
                                   ("task",28,288,false),("note",325,62,false),
                                   ("table",150,430,false),("table with keyboard",150,430,true)] {
            let app=app("reading");app.launchEnvironment["PLAIN_TEST_SCROLL"]="1"
            app.launch()
            let editor=app.textViews["document-editor"]
            XCTAssertTrue(editor.waitForExistence(timeout:10))
            let offline=app.staticTexts.matching(NSPredicate(format:"label BEGINSWITH %@ OR label BEGINSWITH %@","Offline","Read-only:")).firstMatch
            XCTAssertTrue(offline.waitForNonExistence(timeout:10))
            if keyboard {
                editor.coordinate(withNormalizedOffset:.zero).withOffset(CGVector(dx:150,dy:430)).tap()
                XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout:3))
            }
            func state() -> (Double,String) {
                let parts=(editor.value as? String ?? "").components(separatedBy:";selection=")
                return (Double(parts.first?.replacingOccurrences(of:"scroll=",with:"") ?? "") ?? -999,parts.last ?? "")
            }
            let before=state()
            let start=editor.coordinate(withNormalizedOffset:.zero).withOffset(CGVector(dx:x,dy:keyboard ? 260 : y))
            // A short hold plus a drag exercises real touch timing, including from inline controls.
            start.press(forDuration:0.03,thenDragTo:start.withOffset(CGVector(dx:0,dy:-min(220,y+80))),withVelocity:.slow,thenHoldForDuration:0.1)
            let after=state()
            XCTAssertGreaterThan(after.0,before.0+40,name)
            XCTAssertEqual(after.1,before.1,"A swipe must not move the selection: \(name)")
            XCTAssertFalse(app.textFields["note-input"].exists,name)
            XCTAssertFalse(app.staticTexts["launch-notes.md"].exists,name)
            app.terminate()
        }
    }
    func testLongPressSelectionSurvives() throws {
        let app=app("reading");app.launchEnvironment["PLAIN_TEST_SCROLL"]="1";app.launch();defer { app.terminate() }
        let editor=app.textViews["document-editor"];XCTAssertTrue(editor.waitForExistence(timeout:10))
        let point=editor.coordinate(withNormalizedOffset:CGVector(dx:0,dy:0)).withOffset(CGVector(dx:240,dy:62))
        point.doubleTap()
        XCTAssertTrue(app.menuItems["Bold"].waitForExistence(timeout:3))
        point.press(forDuration:1.2)
        let selection=(editor.value as? String ?? "").components(separatedBy:";selection=").last ?? ""
        XCTAssertGreaterThan(Int(selection.components(separatedBy:",").last ?? "") ?? 0,0,"Native selection survives the hold")
        XCTAssertTrue(app.buttons["Indent"].exists)
    }
    func testTaskTapStillTicks() throws {
        let app=app("reading");app.launch();defer { app.terminate() }
        let editor=app.textViews["document-editor"];XCTAssertTrue(editor.waitForExistence(timeout:10))
        let offline=app.staticTexts.matching(NSPredicate(format:"label BEGINSWITH %@ OR label BEGINSWITH %@","Offline","Read-only:")).firstMatch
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
    func testPolishScreenshots() throws {
        for screen in ["recents-header","search-empty","settings","selection","jump-risks","find-matches","dirty-header","more-menu","read-only-menu"] {
            let recents=["recents-header","search-empty","settings"].contains(screen)
            let app=app(screen == "read-only-menu" ? "offline" : "recents")
            if screen == "find-matches" { app.launchEnvironment["PLAIN_TEST_SCROLL"]="1" }
            app.launch();defer { app.terminate() }
            if !recents && screen != "read-only-menu" {
                let file=app.buttons.matching(NSPredicate(format:"label BEGINSWITH %@","plan.md")).firstMatch
                XCTAssertTrue(file.waitForExistence(timeout:10));file.tap()
            }
            if recents {
                let search=app.textFields["Search"];XCTAssertTrue(search.waitForExistence(timeout:10))
                if screen == "search-empty" { search.tap();search.typeText("zzzz") }
                if screen == "settings" {
                    if app.buttons["Settings"].exists { app.buttons["Settings"].tap() }
                    else { app.buttons["Open from Files"].press(forDuration:1);app.buttons["Settings"].tap() }
                    XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout:3))
                }
            } else {
                let editor=app.textViews["document-editor"];XCTAssertTrue(editor.waitForExistence(timeout:10))
                let offline=app.staticTexts.matching(NSPredicate(format:"label BEGINSWITH %@ OR label BEGINSWITH %@","Offline","Read-only:")).firstMatch
                if screen != "read-only-menu" { XCTAssertTrue(offline.waitForNonExistence(timeout:10)) }
                switch screen {
                case "jump-risks":
                    app.buttons["Contents"].tap()
                    let risks=app.buttons["Risks"]
                    if !risks.isHittable { app.swipeUp() }
                    let found=risks.waitForExistence(timeout:3)
                    XCTAssertTrue(found,"Contents must contain the fixture headings")
                    guard found else { shot(app,"jump-unavailable");app.terminate();continue }
                    risks.tap()
                    XCTAssertTrue(app.navigationBars["Contents"].waitForNonExistence(timeout:3))
                case "find-matches":
                    app.buttons["Find"].tap()
                    let find=app.searchFields.firstMatch
                    let found=find.waitForExistence(timeout:3)
                    XCTAssertTrue(found,"Find must open its navigator")
                    guard found else { shot(app,"find-unavailable");app.terminate();continue }
                    find.typeText("build")
                    let match=XCTNSPredicateExpectation(predicate:NSPredicate(format:"value ENDSWITH %@",",5"),object:editor)
                    XCTAssertEqual(XCTWaiter.wait(for:[match],timeout:5),.completed,"Wait for a found word before capture")
                case "read-only-menu":
                    editor.coordinate(withNormalizedOffset:.zero).withOffset(CGVector(dx:240,dy:62)).doubleTap()
                    XCTAssertTrue(app.staticTexts["Read-only: Mac offline"].waitForExistence(timeout:3))
                    XCTAssertFalse(app.menuItems["Bold"].exists)
                    XCTAssertFalse(app.menuItems["Add Note"].exists)
                case "selection":
                    editor.coordinate(withNormalizedOffset:.zero).withOffset(CGVector(dx:240,dy:62)).doubleTap()
                    XCTAssertTrue(app.menuItems.firstMatch.waitForExistence(timeout:3))
                case "dirty-header":
                    editor.coordinate(withNormalizedOffset:.zero).withOffset(CGVector(dx:165,dy:254)).tap();editor.typeText(" ")
                    XCTAssertTrue(app.buttons["Save"].waitForExistence(timeout:3))
                case "more-menu": app.buttons["More"].tap();XCTAssertTrue(app.buttons["Share"].waitForExistence(timeout:3))
                default: break
                }
            }
            shot(app,screen);app.terminate()
        }
    }
    func testDynamicTypeScreenshots() throws {
        for (name,category) in [("xxxl","UICTContentSizeCategoryXXXL"),("accessibility","UICTContentSizeCategoryAccessibilityL")] {
            let app=app("recents")
            app.launchArguments=["-UIPreferredContentSizeCategoryName",category]
            app.launch();defer { app.terminate() }
            let file=app.buttons.matching(NSPredicate(format:"label BEGINSWITH %@","plan.md")).firstMatch
            XCTAssertTrue(file.waitForExistence(timeout:10));shot(app,"type-"+name+"-recents");file.tap()
            let editor=app.textViews["document-editor"];XCTAssertTrue(editor.waitForExistence(timeout:10))
            app.buttons["Contents"].tap()
            let schedule=app.buttons["Schedule"];XCTAssertTrue(schedule.waitForExistence(timeout:3));schedule.tap()
            XCTAssertTrue(app.navigationBars["Contents"].waitForNonExistence(timeout:3))
            shot(app,"type-"+name+"-table")
            editor.coordinate(withNormalizedOffset:.zero).withOffset(CGVector(dx:150,dy:100)).tap()
            XCTAssertTrue(app.buttons["Indent"].waitForExistence(timeout:3))
            shot(app,"type-"+name+"-keyboard")
            app.terminate()
        }
    }
    func testScreenshots() throws {
        XCTAssertNotNil(ProcessInfo.processInfo.environment["PLAIN_FIXTURE_PATH"],"Run ios/bin/shots with its bridge harness")
        for screen in ["recents","reading","dark","editing","editing-dark","contents","unsaved","offline","scrolled","note","note-dark","note-sheet","note-sheet-dark"] {
            let app=app(screen.hasSuffix("-dark") ? "dark" : screen);if screen == "dark" || screen.hasSuffix("-dark") { app.launchArguments=["-AppleInterfaceStyle","Dark"] };app.launch()
            if screen == "recents" { XCTAssertTrue(app.textFields["Search"].waitForExistence(timeout:10)) }
            else {
                let editor=app.textViews["document-editor"];XCTAssertTrue(editor.waitForExistence(timeout:10))
                if screen != "offline" {
                    let offline=app.staticTexts.matching(NSPredicate(format:"label BEGINSWITH %@ OR label BEGINSWITH %@","Offline","Read-only:")).firstMatch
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
                    XCTAssertTrue(app.menuItems["Bold"].waitForExistence(timeout:3))
                    if screen.hasPrefix("note-sheet") {
                        tapEditAction("Add Note",in:app)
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
