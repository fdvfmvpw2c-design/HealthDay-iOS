import XCTest

final class LaunchTests: XCTestCase {
    func testFirstLaunchDoesNotInventHealthData() {
        let app = XCUIApplication(); app.launch()
        XCTAssertTrue(app.buttons["Проанализировать с помощью ИИ"].waitForExistence(timeout: 10) || app.staticTexts["Проанализировать с помощью ИИ"].exists)
        XCTAssertTrue(app.staticTexts["Подключите Huawei Health"].exists)
        app.tabBars.buttons["Настройки"].tap()
        XCTAssertTrue(app.buttons["Подключить Huawei ID"].waitForExistence(timeout: 5))
    }
}
