import XCTest
import AppKit
@testable import Planarium

/// Owner 18.11.2026: the main window starts large, like FIRSTofFIFTH.
final class MainWindowFrameTests: XCTestCase {
    func testFirstStartFillsNinetyTwoPercentCentredAndNeverExceedsTheScreen() {
        let laptop = NSRect(x: 0, y: 0, width: 1728, height: 1079)
        let frame = MainWindowFrame.initialFrame(visible: laptop, minSize: NSSize(width: 800, height: 600))
        XCTAssertEqual(frame.width, 1590); XCTAssertEqual(frame.height, 993)
        XCTAssertEqual(frame.midX, laptop.midX, accuracy: 1); XCTAssertEqual(frame.midY, laptop.midY, accuracy: 1)
        let small = NSRect(x: 0, y: 25, width: 1024, height: 700)
        let tight = MainWindowFrame.initialFrame(visible: small, minSize: NSSize(width: 1000, height: 900))
        XCTAssertEqual(tight.width, 1000, "minimum width wins over the share")
        XCTAssertEqual(tight.height, 700, "never taller than the screen")
        XCTAssertTrue(small.contains(tight))
    }
}
