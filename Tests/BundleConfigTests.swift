import XCTest

final class BundleConfigTests: XCTestCase {
    func testPrefixComesFromTheInfoDictionary() {
        XCTAssertEqual(BundleConfig.resolvePrefix(from: ["DeyeBundlePrefix": "com.me"]), "com.me")
    }

    func testFallbackWhenTheKeyIsMissingEmptyOrNotExpanded() {
        XCTAssertEqual(BundleConfig.resolvePrefix(from: [:]), "com.example")
        XCTAssertEqual(BundleConfig.resolvePrefix(from: ["DeyeBundlePrefix": ""]), "com.example")
        XCTAssertEqual(BundleConfig.resolvePrefix(from: ["DeyeBundlePrefix": "$(BUNDLE_ID_PREFIX)"]), "com.example")
        XCTAssertEqual(BundleConfig.resolvePrefix(from: ["DeyeBundlePrefix": 42]), "com.example", "не строка")
    }

    func testIdentifiersAreBuiltFromThePrefix() {
        XCTAssertEqual(BundleConfig.appGroupID(prefix: "com.me"), "group.com.me.DeyeBattery")
        XCTAssertEqual(BundleConfig.keychainService(prefix: "com.me"), "com.me.DeyeBattery")
        XCTAssertEqual(AppGroup.id, BundleConfig.appGroupID(), "общая группа берётся из того же префикса")
    }
}
