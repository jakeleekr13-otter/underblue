import XCTest
@testable import UnderBlue

final class SteadyTopEdgeTests: XCTestCase {
    func testShorterBarLeavesTheEditorWhereItWas() {
        var edge = SteadyTopEdge()
        edge.update(CGRect(x: 0, y: 165, width: 395, height: 650))
        XCTAssertEqual(edge.extra, 0)
        // The controls scroll and the bar gives up 45 points.
        edge.update(CGRect(x: 0, y: 120, width: 395, height: 695))
        XCTAssertEqual(edge.extra, 45)
        // Back at the top, nothing extra is needed.
        edge.update(CGRect(x: 0, y: 165, width: 395, height: 650))
        XCTAssertEqual(edge.extra, 0)
    }

    func testTallerBarBecomesTheNewEdge() {
        var edge = SteadyTopEdge()
        edge.update(CGRect(x: 0, y: 120, width: 395, height: 695))
        edge.update(CGRect(x: 0, y: 165, width: 395, height: 650))
        XCTAssertEqual(edge.extra, 0)
        edge.update(CGRect(x: 0, y: 120, width: 395, height: 695))
        XCTAssertEqual(edge.extra, 45)
    }

    func testNewWidthStartsOver() {
        var edge = SteadyTopEdge()
        edge.update(CGRect(x: 0, y: 165, width: 395, height: 650))
        edge.update(CGRect(x: 0, y: 120, width: 395, height: 695))
        // Rotation: the old edge says nothing about the new layout.
        edge.update(CGRect(x: 0, y: 60, width: 859, height: 300))
        XCTAssertEqual(edge.extra, 0)
    }
}
