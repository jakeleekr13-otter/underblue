import XCTest
@testable import UnderBlue

/// The .metal files rename each kernel with a #define (release hardening). A name that does not match
/// makes MetalKernels.color return nil, and the owner then falls back without an error. So check each one.
final class KernelNameTests: XCTestCase {
    func testEveryKernelNameLoads() {
        XCTAssertEqual(KernelName.all.count, 28)
        XCTAssertEqual(Set(KernelName.all).count, KernelName.all.count)
        for name in KernelName.all {
            XCTAssertNotNil(MetalKernels.color(name), name)
        }
    }
}
