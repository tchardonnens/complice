import UserNotifications

/// Runs when a push arrives, before it shows: fetches and decrypts what's waiting, so the sender's
/// phone hears "Delivered" within seconds instead of when this phone next opens Complice. The
/// notification itself stays as the server wrote it: nothing decrypted is shown on the lock screen.
final class NotificationService: UNNotificationServiceExtension {
    private let lock = NSLock()
    private var handler: ((UNNotificationContent) -> Void)?
    private var content: UNNotificationContent?

    override func didReceive(_ request: UNNotificationRequest, withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void) {
        lock.withLock {
            handler = contentHandler
            content = request.content
        }
        Task {
            _ = try? await SecureChannel.receive() // decrypts, acknowledges and sends the delivered receipts
            finish()
        }
    }

    /// iOS gives about 30 seconds; the notification shows anyway.
    override func serviceExtensionTimeWillExpire() { finish() }

    private func finish() {
        let (handler, content) = lock.withLock { () -> (((UNNotificationContent) -> Void)?, UNNotificationContent?) in
            defer { self.handler = nil }
            return (self.handler, self.content)
        }
        if let handler, let content { handler(content) }
    }
}
