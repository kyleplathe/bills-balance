import XCTest
@testable import BillsAndBalance

final class GrokPairingTests: XCTestCase {
    func testGeneratedCodesUseTheUnambiguousAlphabet() {
        let code = GrokPairing.makeCode()
        XCTAssertEqual(code.count, GrokPairing.length)
        XCTAssertTrue(code.allSatisfy { GrokPairing.alphabet.contains($0) })
        XCTAssertFalse(code.contains("0"))
        XCTAssertFalse(code.contains("O"))
        XCTAssertFalse(code.contains("1"))
        XCTAssertFalse(code.contains("I"))
    }

    func testNormalizeIgnoresHyphenAndCase() {
        XCTAssertEqual(GrokPairing.normalize("ab12-cd34"), "AB12CD34")
        XCTAssertTrue(GrokPairing.isWellFormed("AB12-CD34"))
        XCTAssertFalse(GrokPairing.isWellFormed("SHORT"))
        XCTAssertEqual(GrokPairing.display("AB12CD34"), "AB12-CD34")
    }
}
