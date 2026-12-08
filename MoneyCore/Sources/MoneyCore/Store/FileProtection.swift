import Foundation

extension Data.WritingOptions {
    /// For a file only the open app reads (imports, Ask history, a backup being shared): written atomically and
    /// readable only while the device is unlocked. A Mac app can't create a file in that class (the write fails with
    /// "Operation not permitted"), so on the Mac it's readable once the Mac has been unlocked since starting up, like
    /// the store. The Mac's disk encryption and the app's container keep it from other apps.
    public static var privateFile: Data.WritingOptions {
        #if os(macOS)
        [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        #else
        [.atomic, .completeFileProtection]
        #endif
    }
}
