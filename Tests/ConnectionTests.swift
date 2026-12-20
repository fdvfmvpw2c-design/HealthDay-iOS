import XCTest
@testable import HealthDay

final class ConnectionTests: XCTestCase {
    func testBrokerRequiresHTTPSOriginWithoutUserInfoOrQuery() {
        for value in ["http://local.test", "https://user:password@host.test", "https://host.test/path", "https://host.test?secret=x", "https://host.test#fragment"] {
            var config = ConnectionConfig(); config.brokerURL = value
            XCTAssertNil(config.url, value)
        }
        var config = ConnectionConfig(); config.brokerURL = "https://my-broker.example"
        XCTAssertNotNil(config.url)
    }
    func testTokenResponseCannotTurnMissingTokensIntoSession() {
        XCTAssertThrowsError(try Broker.tokens(.object([:])))
        XCTAssertThrowsError(try Broker.tokens(.object(["access_token": .string("a"), "refresh_token": .string("r"), "expires_in": .number(-1)])))
    }
}
