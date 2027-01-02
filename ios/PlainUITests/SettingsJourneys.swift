import XCTest
import UIKit

/// Settings, against the Macs of bin/fixture: 7495 answers as the pairing contract says, and 7497 is an older
/// one, with no folders to tell. 7496 takes a call and never answers; nothing listens on 7499. A simulator has no camera: what it
/// would have read is given to the app.
@MainActor
class SettingsCase:XCTestCase {
    static let token="plain-fixture-token"
    func code(_ name:String="M5%20Max",port:Int=7495,token:String=SettingsCase.token,v:Int=1) -> String { "plain://pair?v=\(v)&name=\(name)&host=127.0.0.1&port=\(port)&token=\(token)" }
    func app(macs:String?="",scan:String?=nil,screen:String="recents",arguments:[String]=[]) -> XCUIApplication {
        let app=XCUIApplication()
        app.launchEnvironment["PLAIN_TEST_SCREEN"]=screen
        app.launchEnvironment["PLAIN_TEST_BRIDGE_PATH"]=ProcessInfo.processInfo.environment["PLAIN_FIXTURE_PATH"]
        app.launchEnvironment["PLAIN_LOOPBACK_TEST_LOGIN"]="owner@example.test"
        app.launchEnvironment["PLAIN_TEST_MACS"]=macs
        if let scan { app.launchEnvironment["PLAIN_TEST_SCAN"]=scan }
        app.launchArguments=arguments
        return app
    }
    func openSettings(_ app:XCUIApplication) {
        app.launch()
        let gear=app.buttons["Settings"];XCTAssertTrue(gear.waitForExistence(timeout:10));gear.tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout:5))
    }
    /// A row of Settings, not of the list of files behind it.
    func row(_ title:String,in app:XCUIApplication) -> XCUIElement { app.collectionViews.buttons.matching(NSPredicate(format:"label BEGINSWITH %@",title)).firstMatch }
    func said(_ words:String,in app:XCUIApplication) -> XCUIElement { app.descendants(matching:.any).matching(NSPredicate(format:"label CONTAINS %@",words)).firstMatch }
    func sees(_ words:String,in app:XCUIApplication,within seconds:TimeInterval=5,line:UInt=#line) { XCTAssertTrue(said(words,in:app).waitForExistence(timeout:seconds),words,line:line) }
    /// The color of the page beside the text, as on screen: "#RRGGBB".
    func page(_ app:XCUIApplication,at height:CGFloat=0.6) -> String {
        let image=app.screenshot().image.cgImage!,at=CGPoint(x:CGFloat(image.width)*0.02,y:CGFloat(image.height)*height)
        var pixel=[UInt8](repeating:0,count:4)
        let context=CGContext(data:&pixel,width:1,height:1,bitsPerComponent:8,bytesPerRow:4,space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image,in:CGRect(x:-at.x,y:at.y-CGFloat(image.height)+1,width:CGFloat(image.width),height:CGFloat(image.height)))
        return String(format:"#%02X%02X%02X",pixel[0],pixel[1],pixel[2])
    }
    func eventually(_ color:String,_ app:XCUIApplication,_ words:String,at height:CGFloat=0.6,line:UInt=#line) {
        for _ in 0..<20 where page(app,at:height) != color { usleep(200_000) }
        XCTAssertEqual(page(app,at:height),color,words,line:line)
    }
    func shot(_ app:XCUIApplication,_ name:String) {
        let attachment=XCTAttachment(screenshot:app.screenshot());attachment.name=name;attachment.lifetime = .keepAlways;add(attachment)
    }
}

@MainActor
final class SettingsJourneys:SettingsCase {
    func testAScannedCodeAddsItsMacAndListsItsFilesThenRemoveAsksFirst() {
        let app=app(scan:code());openSettings(app);defer { app.terminate() }
        sees("Open and edit a Mac's files here. That Mac needs Plain too.",in:app)
        row("Add a Mac",in:app).tap()
        sees("Connected",in:app,within:10)
        XCTAssertFalse(said("That Mac needs Plain too",in:app).exists)
        app.buttons["Close"].firstMatch.tap()
        let file=app.buttons.matching(NSPredicate(format:"label BEGINSWITH %@","plan.md")).firstMatch
        XCTAssertTrue(file.waitForExistence(timeout:10),"Its files are in the list")
        app.buttons["Settings"].tap()
        row("M5 Max",in:app).tap()
        for words in ["127.0.0.1","Folders you can open","~/projects","~/clients","~/.claude/plans","Change them in Plain on that Mac."] { sees(words,in:app) }
        app.buttons["Remove This Mac"].tap()
        let ask=app.alerts["Remove M5 Max?"];XCTAssertTrue(ask.waitForExistence(timeout:3))
        ask.buttons["Cancel"].tap();XCTAssertTrue(app.buttons["Remove This Mac"].waitForExistence(timeout:3))
        app.buttons["Remove This Mac"].tap();app.alerts.buttons["Remove"].tap()
        sees("That Mac needs Plain too",in:app)
        app.buttons["Close"].firstMatch.tap()
        XCTAssertTrue(file.waitForNonExistence(timeout:5),"Its files leave the list")
    }
    func testEachCodeThatDoesNotWorkSaysWhyAndAddsNothing() {
        for (scan,title,detail) in [("https://example.com","That code is not from Plain","Use the one in Plain's Settings on your Mac, under iPhone."),
                                    (code(v:2),"That code is not from Plain","Use the one"),
                                    (code(token:"old"),"That code no longer works","Use the one in Plain's Settings on M5 Max, under iPhone.")] {
            let app=app(scan:scan);openSettings(app);row("Add a Mac",in:app).tap()
            sees(title,in:app);sees(detail,in:app);XCTAssertTrue(app.buttons["Type the Code Instead"].exists)
            app.buttons["Close"].firstMatch.tap();sees("That Mac needs Plain too",in:app);app.terminate()
        }
        let app=app(scan:code(port:7499));openSettings(app);defer { app.terminate() };row("Add a Mac",in:app).tap()
        sees("M5 Max does not answer",in:app)
        app.buttons["Try Again"].tap();sees("M5 Max does not answer",in:app)
        XCTAssertTrue(app.buttons["Scan Another Code"].exists)
        app.buttons["Close"].firstMatch.tap();sees("That Mac needs Plain too",in:app)
    }
    func testWithoutACameraTheCodeIsPasted() {
        let app=app();openSettings(app);defer { app.terminate() };row("Add a Mac",in:app).tap()
        sees("Plain can't use the camera",in:app);XCTAssertTrue(app.buttons["Open iPhone Settings"].exists)
        app.buttons["Type the Code Instead"].tap()
        let field=app.secureTextFields["Code"];XCTAssertTrue(field.waitForExistence(timeout:5))
        XCTAssertFalse(app.buttons["Add Mac"].isEnabled);XCTAssertTrue(app.buttons["Paste"].exists)
        field.tap();field.typeText("hello");app.buttons["Add Mac"].tap()
        sees("That code is not from Plain",in:app)
        UIPasteboard.general.string=code()
        app.buttons["Paste"].tap()
        // iOS asks before it hands over what another app copied.
        let allow=XCUIApplication(bundleIdentifier:"com.apple.springboard").buttons["Allow Paste"]
        if allow.waitForExistence(timeout:5) { allow.tap() }
        XCTAssertFalse(said(Self.token,in:app).exists,"The code is not shown")
        app.buttons["Add Mac"].tap()
        sees("Connected",in:app,within:10)
    }
    func testANewCodeBringsAMacBackAndAnOlderMacListsNoFolders() {
        let app=app(macs:"M5 Max|7495|old,MacBook Air|7497|\(Self.token)",scan:code());openSettings(app);defer { app.terminate() }
        sees("Needs the new code",in:app);sees("Connected",in:app)
        row("MacBook Air",in:app).tap();sees("Connected",in:app);XCTAssertFalse(said("Folders you can open",in:app).exists)
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout:5))
        row("M5 Max",in:app).tap()
        sees("That Mac has a new code. It is in Plain's Settings there, under iPhone.",in:app)
        app.buttons["Scan New Code"].tap()
        sees("Folders you can open",in:app,within:10);XCTAssertFalse(app.buttons["Scan New Code"].exists)
    }
    func testFontAndSizeShowAtOnceInAnOpenNoteAndAreKept() throws {
        let first=app(macs:nil,screen:"reading");first.launch()
        let editor=first.textViews["document-editor"];XCTAssertTrue(editor.waitForExistence(timeout:10))
        XCTAssertTrue(first.staticTexts.matching(NSPredicate(format:"label BEGINSWITH %@","Read-only:")).firstMatch.waitForNonExistence(timeout:10))
        let text=try XCTUnwrap(editor.value as? String)
        shot(first,"note-sans")
        first.buttons["More"].tap();first.buttons["Settings"].tap()
        let follows=first.switches["Use the iPhone's text size"];XCTAssertTrue(follows.waitForExistence(timeout:5))
        XCTAssertEqual(follows.value as? String,"1","It starts as the iPhone's text size");XCTAssertFalse(first.sliders.firstMatch.exists)
        let sample=first.descendants(matching:.any)["TextSample"].firstMatch,height=sample.frame.height
        row("Font",in:first).tap();first.buttons["System Mono"].tap();XCTAssertTrue(first.buttons["System Mono"].isSelected);XCTAssertFalse(first.buttons["System Sans"].isSelected)
        first.navigationBars.buttons.firstMatch.tap();XCTAssertTrue(follows.waitForExistence(timeout:5))
        follows.switches.firstMatch.exists ? follows.switches.firstMatch.tap() : follows.tap()
        let slider=first.sliders.firstMatch;XCTAssertTrue(slider.waitForExistence(timeout:3));slider.adjust(toNormalizedSliderPosition:0.75)
        XCTAssertGreaterThan(sample.frame.height,height+20,"The sample grows with the slider")
        shot(first,"settings-mono-large")
        first.buttons["Close"].firstMatch.tap()
        XCTAssertTrue(first.buttons["More"].waitForExistence(timeout:5));sleep(1)
        shot(first,"note-mono-large")
        XCTAssertEqual(editor.value as? String,text);XCTAssertFalse(first.buttons["Save"].exists,"A change of look is no edit")
        first.terminate()
        let second=app();second.launchEnvironment["PLAIN_TEST_KEPT"]="1";openSettings(second);defer { second.terminate() }
        XCTAssertTrue(second.sliders.firstMatch.exists,"Kept after the app closes");XCTAssertTrue(row("Font",in:second).label.contains("System Mono"))
    }
}

/// Pictures of each screen. bin/build leaves them out: run them with -only-testing:PlainPhoneUITests/SettingsPictures.
@MainActor
final class SettingsPictures:SettingsCase {
    private static let largest=["-UIPreferredContentSizeCategoryName","UICTContentSizeCategoryAccessibilityXXXL"]
    func testSettingsLight() { settings("") }
    func testSettingsDark() { settings("-dark",screen:"recents-dark") }
    func testSettingsLargestText() { settings("-largest",arguments:Self.largest) }
    func testAddAMacLight() { addAMac("") }
    func testAddAMacDark() { addAMac("-dark",screen:"recents-dark") }
    func testAddAMacLargestText() { addAMac("-largest",arguments:Self.largest) }
    private func run(_ screen:String,_ arguments:[String],macs:String="",scan:String?=nil,_ body:(XCUIApplication)->Void) {
        let app=app(macs:macs,scan:scan,screen:screen,arguments:arguments);openSettings(app);body(app);app.terminate()
    }
    private func tap(_ title:String,in app:XCUIApplication) {
        let button=title == "Add a Mac" ? row(title,in:app) : app.buttons[title].firstMatch
        for _ in 0..<6 where !(button.exists && button.isHittable) { app.swipeUp() }
        button.tap()
    }
    private func settings(_ suffix:String,screen:String="recents",arguments:[String]=[]) {
        let two="M5 Max|7495|\(Self.token),MacBook Air|7499|\(Self.token)"
        func pages(_ app:XCUIApplication,_ name:String) {
            sleep(1);shot(app,name+suffix)
            if suffix == "-largest" { for page in 2...4 { app.swipeUp();sleep(1);shot(app,name+suffix+"-\(page)") } }
        }
        run(screen,arguments,macs:two) { app in
            _=app.staticTexts["Not reachable"].waitForExistence(timeout:5)
            pages(app,"1-settings")
            let air=row("MacBook Air",in:app)
            for _ in 0..<4 where !air.isHittable { app.swipeDown() }
            air.tap();sees("Try Again",in:app);pages(app,"3-not-reachable")
        }
        run(screen,arguments,macs:"M5 Max|7495|\(Self.token)") { app in
            let mac=row("M5 Max",in:app)
            for _ in 0..<4 where !(mac.exists && mac.isHittable) { app.swipeUp() }
            mac.tap();_=app.buttons["Remove This Mac"].waitForExistence(timeout:3);pages(app,"3-one-mac")
            tap("Remove This Mac",in:app);_=app.alerts.firstMatch.waitForExistence(timeout:3);sleep(1);shot(app,"3-remove"+suffix)
        }
        run(screen,arguments,macs:"M5 Max|7495|old") { app in
            let mac=row("M5 Max",in:app)
            for _ in 0..<4 where !(mac.exists && mac.isHittable) { app.swipeUp() }
            mac.tap();_=app.buttons["Scan New Code"].waitForExistence(timeout:3);pages(app,"3-new-code")
        }
        run(screen,arguments) { app in pages(app,"1-no-mac-yet") }
    }
    private func addAMac(_ suffix:String,screen:String="recents",arguments:[String]=[]) {
        run(screen,arguments,scan:"") { app in tap("Add a Mac",in:app);sleep(1);shot(app,"2-add-a-mac"+suffix) }
        run(screen,arguments,scan:"https://example.com") { app in tap("Add a Mac",in:app);sleep(1);shot(app,"2-another-code"+suffix) }
        run(screen,arguments,scan:code(port:7496)) { app in tap("Add a Mac",in:app);sees("Connecting to M5 Max",in:app);sleep(1);shot(app,"2-connecting"+suffix) }
        run(screen,arguments,scan:code(port:7499)) { app in tap("Add a Mac",in:app);sees("does not answer",in:app);sleep(1);shot(app,"2-no-answer"+suffix) }
        run(screen,arguments) { app in
            tap("Add a Mac",in:app);sees("Plain can't use the camera",in:app);sleep(1);shot(app,"2-no-camera"+suffix)
            tap("Type the Code Instead",in:app);XCTAssertTrue(app.secureTextFields["Code"].waitForExistence(timeout:5));sleep(1);shot(app,"2-type-the-code"+suffix)
        }
    }
}
