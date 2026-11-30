import XCTest
@testable import MyDiffuser

/// Reads the built app itself: what App Store Connect checks on upload.
final class AppStoreReadinessTests: XCTestCase {
    private var bundle: Bundle { Bundle(for: AppModel.self) }

    func testThePrivacyManifestIsInTheApp() throws {
        let url = try XCTUnwrap(bundle.url(forResource: "PrivacyInfo", withExtension: "xcprivacy"), "PrivacyInfo.xcprivacy is not in the built app: uploads that use UserDefaults are rejected without it")
        let plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil) as? [String: Any])
        XCTAssertEqual(plist["NSPrivacyTracking"] as? Bool, false, "the app tracks nothing")
        XCTAssertEqual((plist["NSPrivacyTrackingDomains"] as? [Any])?.count, 0)
        XCTAssertEqual((plist["NSPrivacyCollectedDataTypes"] as? [Any])?.count, 0, "the app collects no data")
    }

    func testUserDefaultsIsDeclaredWithTheRightReason() throws {
        let url = try XCTUnwrap(bundle.url(forResource: "PrivacyInfo", withExtension: "xcprivacy"))
        let plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil) as? [String: Any])
        let apis = try XCTUnwrap(plist["NSPrivacyAccessedAPITypes"] as? [[String: Any]])
        let defaults = apis.first { $0["NSPrivacyAccessedAPIType"] as? String == "NSPrivacyAccessedAPICategoryUserDefaults" }
        XCTAssertEqual(defaults?["NSPrivacyAccessedAPITypeReasons"] as? [String], ["CA92.1"], "the app uses UserDefaults only for its own settings")
        XCTAssertEqual(apis.count, 1, "only UserDefaults is declared: if another required-reason API is added, declare it here and run ios/check-privacy-apis.sh")
    }

    func testTheAppSaysItUsesOnlyExemptEncryption() {
        XCTAssertEqual(bundle.object(forInfoDictionaryKey: "ITSAppUsesNonExemptEncryption") as? Bool, false)
    }

    func testTheVersionAndBuildNumbersAreRealValues() throws {
        let version = try XCTUnwrap(bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
        let build = try XCTUnwrap(bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String)
        XCTAssertFalse(version.contains("$("), "the version variable was not expanded: \(version)")
        XCTAssertFalse(build.contains("$("), "the build variable was not expanded: \(build)")
        XCTAssertNotNil(version.range(of: #"^\d+\.\d+(\.\d+)?$"#, options: .regularExpression), "the version looks like 1.0.0: \(version)")
        XCTAssertNotNil(Int(build), "the build number is a whole number: \(build)")
    }

    func testTheAppDeclaresWhyItNeedsBluetoothAndTheLocalNetwork() {
        for key in ["NSBluetoothAlwaysUsageDescription", "NSLocalNetworkUsageDescription"] {
            let text = bundle.object(forInfoDictionaryKey: key) as? String
            XCTAssertNotNil(text, key); XCTAssertGreaterThan(text?.count ?? 0, 20, "\(key) should explain itself in a sentence")
        }
    }

    func testTheIconIsInTheApp() {
        let icons = bundle.object(forInfoDictionaryKey: "CFBundleIcons") as? [String: Any]
        let primary = icons?["CFBundlePrimaryIcon"] as? [String: Any]
        XCTAssertEqual(primary?["CFBundleIconName"] as? String, "AppIcon")
    }
}
