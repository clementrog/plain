import XCTest
@testable import PlainPhone

final class RecentTimeTests:XCTestCase {
    func testDateWordingWithFixedNow() {
        var calendar=Calendar(identifier:.gregorian)
        calendar.timeZone=TimeZone(secondsFromGMT:0)!
        let locale=Locale(identifier:"en_GB")
        func date(_ year:Int,_ month:Int,_ day:Int,_ hour:Int=12) -> Date {
            calendar.date(from:DateComponents(year:year,month:month,day:day,hour:hour))!
        }
        let now=date(2026,12,8)
        func label(_ value:Date) -> String { recentTime(value.timeIntervalSince1970,now:now,calendar:calendar,locale:locale) }
        XCTAssertEqual(label(date(2026,12,8,9)),"09:00")
        XCTAssertEqual(label(date(2026,12,7)),"Yesterday")
        XCTAssertEqual(label(date(2026,12,6)),"Sunday")
        XCTAssertEqual(label(date(2026,12,2)),"Wednesday")
        XCTAssertEqual(label(date(2026,12,1)),"1 Dec")
        XCTAssertEqual(label(date(2026,11,12)),"12 Nov")
        XCTAssertEqual(label(date(2025,11,12)),"12 Nov 2025")
    }
}
