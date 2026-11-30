import SwiftUI

/// The app's colors, taken from the icon: bright cyan on navy. Both are defined in the asset catalog with a light and a dark version.
/// - accent: a deeper teal (#007A75) in light mode, where bright cyan would be unreadable on white (1.4:1), and the icon's cyan (#00F2EA) in dark mode.
/// - onAccent: what to draw on top of the accent (the selected day circles): white in light mode, the icon's navy (#03101F) in dark mode.
/// Warnings stay orange and errors red: those colors carry meaning.
enum Brand {
    static let accent = Color("AccentColor")
    static let onAccent = Color("OnAccent")
}
