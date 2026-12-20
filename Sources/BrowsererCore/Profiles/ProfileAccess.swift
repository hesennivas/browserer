import Foundation

/// The system refused to read a browser's profile list. On macOS this is the "data from other
/// apps" protection: reads stay blocked until the user allows Browserer for that browser in
/// Privacy & Security > Files & Folders.
public struct ProfileAccessBlocked: Error, Hashable, Sendable {
    public init() {}
}

enum ProfileFileReader {
    /// The file's bytes, `nil` when it is missing or unreadable for another reason, or
    /// `ProfileAccessBlocked` when the read was refused for lack of permission.
    static func read(_ url: URL) throws(ProfileAccessBlocked) -> Data? {
        do {
            return try Data(contentsOf: url)
        } catch {
            if isPermissionDenied(error) { throw ProfileAccessBlocked() }
            return nil
        }
    }

    static func isPermissionDenied(_ error: any Error) -> Bool {
        if let cocoa = error as? CocoaError, cocoa.code == .fileReadNoPermission {
            return true
        }
        let underlying = (error as NSError).userInfo[NSUnderlyingErrorKey] as? NSError
        guard let posix = underlying, posix.domain == NSPOSIXErrorDomain else { return false }
        return posix.code == Int(EPERM) || posix.code == Int(EACCES)
    }
}
