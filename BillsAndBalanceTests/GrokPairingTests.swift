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
        XCTAssertEqual(GrokPairing.normalize("ab23-cd45"), "AB23CD45")
        XCTAssertTrue(GrokPairing.isWellFormed("AB23-CD45"))
        XCTAssertFalse(GrokPairing.isWellFormed("SHORT"))
        XCTAssertEqual(GrokPairing.display("AB23CD45"), "AB23-CD45")
        XCTAssertEqual(GrokPairing.normalize("AB12-CD34"), "AB2CD34")
    }
}
