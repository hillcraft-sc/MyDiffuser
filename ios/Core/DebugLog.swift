import Foundation

/// Developer logging, compiled out of release builds. View with: xcrun simctl spawn booted log stream --predicate 'eventMessage CONTAINS "AROMA"'
enum DebugLog {
    #if DEBUG
    static func log(_ message: @autoclosure () -> String) { NSLog("AROMA %@", message()) }
    #else
    @inline(__always) static func log(_ message: @autoclosure () -> String) {}
    #endif
}
