import AppKit
import BrowsererCore
import Carbon.HIToolbox
import os

/// Registers Apple Event handlers for `kAEGetURL` and `kAEOpenDocuments`, cleans incoming URLs,
/// resolves the sender app bundle ID, and delivers `InterceptedLink` values on the main actor.
@MainActor
final class URLInterceptor: NSObject, LinkIntercepting {
    private let cleaner: any URLCleaning
    var cleansURLs = true
    private let logger = Logger(subsystem: "com.hesennivas.browserer", category: "URLInterceptor")
    private let signposter = OSSignposter(subsystem: "com.hesennivas.browserer", category: "Interception")
    private var handler: (@MainActor (InterceptedLink) -> Void)?
    private var isInstalled = false

    init(cleaner: any URLCleaning) {
        self.cleaner = cleaner
        super.init()
    }

    func install(handler: @escaping @MainActor (InterceptedLink) -> Void) {
        self.handler = handler
        guard !isInstalled else { return }

        let manager = NSAppleEventManager.shared()
        manager.setEventHandler(
            self,
            andSelector: #selector(handleGetURL(_:withReplyEvent:)),
            forEventClass: AEEventClass(kInternetEventClass),
            andEventID: AEEventID(kAEGetURL)
        )
        manager.setEventHandler(
            self,
            andSelector: #selector(handleOpenDocuments(_:withReplyEvent:)),
            forEventClass: AEEventClass(kCoreEventClass),
            andEventID: AEEventID(kAEOpenDocuments)
        )
        isInstalled = true
    }

    func uninstall() {
        guard isInstalled else { return }
        let manager = NSAppleEventManager.shared()
        manager.removeEventHandler(
            forEventClass: AEEventClass(kInternetEventClass),
            andEventID: AEEventID(kAEGetURL)
        )
        manager.removeEventHandler(
            forEventClass: AEEventClass(kCoreEventClass),
            andEventID: AEEventID(kAEOpenDocuments)
        )
        isInstalled = false
    }

    @objc
    private func handleGetURL(_ event: NSAppleEventDescriptor, withReplyEvent replyEvent: NSAppleEventDescriptor) {
        signposter.emitEvent("LinkReceived", "kAEGetURL")
        guard let rawString = event.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))?.stringValue,
              let originalURL = URL(string: rawString)
        else {
            logger.warning("Received kAEGetURL without a valid URL")
            return
        }

        let senderBundleID = resolveSenderBundleID(from: event)
        deliver(originalURL: originalURL, sourceBundleID: senderBundleID)
    }

    @objc
    private func handleOpenDocuments(_ event: NSAppleEventDescriptor, withReplyEvent replyEvent: NSAppleEventDescriptor) {
        signposter.emitEvent("LinkReceived", "kAEOpenDocuments")
        guard let directObject = event.paramDescriptor(forKeyword: AEKeyword(keyDirectObject)) else {
            logger.warning("Received kAEOpenDocuments without direct object")
            return
        }

        let senderBundleID = resolveSenderBundleID(from: event)
        let urls = extractFileURLs(from: directObject)
        for fileURL in urls {
            deliver(originalURL: fileURL, sourceBundleID: senderBundleID)
        }
    }

    private func deliver(originalURL: URL, sourceBundleID: String?) {
        let cleaned = cleansURLs ? cleaner.clean(originalURL) : originalURL
        let link = InterceptedLink(
            url: cleaned,
            originalURL: originalURL,
            sourceBundleID: sourceBundleID,
            heldModifiers: Self.currentModifiers()
        )
        handler?(link)
    }

    /// Modifier keys physically held right now (the user's click that produced this event).
    private static func currentModifiers() -> Set<ModifierKey> {
        let flags = NSEvent.modifierFlags.intersection(.deviceIndependentFlagsMask)
        var keys: Set<ModifierKey> = []
        if flags.contains(.shift) { keys.insert(.shift) }
        if flags.contains(.control) { keys.insert(.control) }
        if flags.contains(.option) { keys.insert(.option) }
        if flags.contains(.command) { keys.insert(.command) }
        if flags.contains(.function) { keys.insert(.function) }
        return keys
    }

    private func resolveSenderBundleID(from event: NSAppleEventDescriptor) -> String? {
        guard let pidDescriptor = event.attributeDescriptor(forKeyword: AEKeyword(keySenderPIDAttr)) else {
            return nil
        }
        let pid = pid_t(pidDescriptor.int32Value)
        guard pid > 0, pid != ProcessInfo.processInfo.processIdentifier else {
            return nil
        }
        guard let bundleID = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier else {
            return nil
        }
        if bundleID == Bundle.main.bundleIdentifier || bundleID == "com.hesennivas.browserer" {
            return nil
        }
        return bundleID
    }

    private func extractFileURLs(from descriptor: NSAppleEventDescriptor) -> [URL] {
        if descriptor.descriptorType == typeAEList || descriptor.numberOfItems > 0 {
            let count = descriptor.numberOfItems
            guard count > 0 else { return [] }
            var urls: [URL] = []
            urls.reserveCapacity(count)
            for index in 1...count {
                if let item = descriptor.atIndex(index), let url = fileURL(from: item) {
                    urls.append(url)
                }
            }
            return urls
        }
        if let single = fileURL(from: descriptor) {
            return [single]
        }
        return []
    }

    private func fileURL(from descriptor: NSAppleEventDescriptor) -> URL? {
        if let url = descriptor.fileURLValue {
            return url
        }
        if let coerced = descriptor.coerce(toDescriptorType: typeFileURL),
           let raw = String(data: coerced.data, encoding: .utf8),
           let url = URL(string: raw)
        {
            return url
        }
        return nil
    }
}
