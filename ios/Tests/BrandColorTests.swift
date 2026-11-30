import UIKit
import XCTest
@testable import MyDiffuser

/// Reads the real colors from the app's asset catalog and checks them: readable on the screen backgrounds in both modes, and true to the icon.
final class BrandColorTests: XCTestCase {
    private let light = UITraitCollection(userInterfaceStyle: .light)
    private let dark = UITraitCollection(userInterfaceStyle: .dark)

    private func brand(_ name: String, _ traits: UITraitCollection) throws -> UIColor {
        try XCTUnwrap(UIColor(named: name, in: Bundle(for: AppModel.self), compatibleWith: traits), "\(name) is missing from the asset catalog")
    }
    private func rgb(_ color: UIColor, _ traits: UITraitCollection) -> (r: CGFloat, g: CGFloat, b: CGFloat) {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        color.resolvedColor(with: traits).getRed(&r, green: &g, blue: &b, alpha: &a)
        return (r, g, b)
    }
    /// WCAG relative luminance and contrast ratio.
    private func luminance(_ c: (r: CGFloat, g: CGFloat, b: CGFloat)) -> Double {
        func f(_ v: CGFloat) -> Double { let v = Double(v); return v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * f(c.r) + 0.7152 * f(c.g) + 0.0722 * f(c.b)
    }
    private func contrast(_ a: UIColor, _ b: UIColor, _ traits: UITraitCollection) -> Double {
        let (la, lb) = (luminance(rgb(a, traits)), luminance(rgb(b, traits)))
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }
    private func hue(_ c: UIColor, _ traits: UITraitCollection) -> CGFloat {
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        c.resolvedColor(with: traits).getHue(&h, saturation: &s, brightness: &b, alpha: &a); return h * 360
    }
    private func hex(_ c: UIColor, _ traits: UITraitCollection) -> String {
        let v = rgb(c, traits); return String(format: "%02X%02X%02X", Int((v.r * 255).rounded()), Int((v.g * 255).rounded()), Int((v.b * 255).rounded()))
    }

    func testTheAccentIsReadableOnEveryScreenBackgroundInBothModes() throws {
        let backgrounds: [(String, UIColor)] = [("background", .systemBackground), ("grouped", .systemGroupedBackground), ("card", .secondarySystemGroupedBackground)]
        for traits in [light, dark] {
            let accent = try brand("AccentColor", traits)
            for (name, background) in backgrounds {
                let ratio = contrast(accent, background, traits)
                XCTAssertGreaterThanOrEqual(ratio, 4.5, "accent on \(name) (\(traits.userInterfaceStyle == .dark ? "dark" : "light")) is only \(ratio)")
            }
        }
    }

    func testWhatIsDrawnOnTheAccentIsReadableInBothModes() throws {
        for traits in [light, dark] {
            let ratio = contrast(try brand("OnAccent", traits), try brand("AccentColor", traits), traits)
            XCTAssertGreaterThanOrEqual(ratio, 4.5, "the selected day letters on the accent (\(traits.userInterfaceStyle == .dark ? "dark" : "light")) are only \(ratio)")
        }
    }

    func testDarkModeUsesTheIconsOwnColors() throws {
        XCTAssertEqual(hex(try brand("AccentColor", dark), dark), "00F2EA", "dark mode accent is the icon's cyan")
        XCTAssertEqual(hex(try brand("OnAccent", dark), dark), "03101F", "dark mode text on the accent is the icon's navy")
        XCTAssertEqual(hex(try brand("OnAccent", light), light), "FFFFFF")
    }

    func testLightModeStaysInTheIconsColorFamily() throws {
        let lightHue = hue(try brand("AccentColor", light), light), darkHue = hue(try brand("AccentColor", dark), dark)
        XCTAssertEqual(lightHue, darkHue, accuracy: 6, "the deeper light-mode teal must be the same hue as the icon's cyan (\(lightHue) vs \(darkHue))")
        XCTAssertNotEqual(hex(try brand("AccentColor", light), light), hex(try brand("AccentColor", dark), dark), "light mode needs a darker shade: bright cyan is unreadable on white")
    }
}
