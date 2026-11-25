import SwiftUI
import UserNotifications
import WidgetKit

/// Everything both tabs show, loaded from the server. Errors from a refresh show inline (they're
/// usually "Tailscale is off"); errors from something the user just did show as an alert.
@MainActor @Observable
final class AppModel {
    var partner: Mood?
    var received: [PhotoInfo] = []
    var sent: [PhotoInfo] = []
    var connectionProblem: String?
    var alert: String?
    var showSettings = false
    var sendingPhoto = false
    /// iOS hasn't asked about notifications yet: the Photos tab offers to turn them on, in context
    /// rather than at launch.
    var canAskForNotifications = false
    /// Bumped after each successful send, to trigger haptics.
    var sentCount = 0

    func refresh() async {
        do {
            async let mood = API.partnerMood()
            async let pending = API.pendingPhotos()
            async let mine = API.sentPhotos()
            (partner, received, sent) = try await (mood, pending, mine)
            connectionProblem = nil
            WidgetCenter.shared.reloadAllTimelines()
            let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
            canAskForNotifications = status == .notDetermined
            // The server ignores a token it already has, so registering on every refresh is cheap.
            if status == .authorized || status == .provisional { UIApplication.shared.registerForRemoteNotifications() }
        } catch is CancellationError {
            // The app went inactive mid-refresh (an alert, Control Center); the next activation refreshes.
        } catch let error as URLError where error.code == .cancelled {
        } catch {
            connectionProblem = describe(error)
        }
    }

    /// While the app is in the foreground: refresh now, then again whenever the server says the
    /// couple changed. Reconnects with backoff; returns when the calling task is cancelled.
    func stayLive() async {
        var backoff = 1.0
        while !Task.isCancelled {
            if let socket = try? URLSession.shared.webSocketTask(with: API.eventsRequest()) {
                socket.resume()
                await refresh() // catch up on anything missed while disconnected
                do {
                    while !Task.isCancelled {
                        // receive() ignores task cancellation; cancelling the socket ends it.
                        _ = try await withTaskCancellationHandler {
                            try await socket.receive()
                        } onCancel: {
                            socket.cancel(with: .goingAway, reason: nil)
                        }
                        backoff = 1
                        await refresh()
                    }
                } catch {
                    socket.cancel(with: .goingAway, reason: nil)
                }
            }
            try? await Task.sleep(for: .seconds(backoff))
            backoff = min(backoff * 2, 30)
        }
    }

    func enableNotifications() async {
        if (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) == true {
            UIApplication.shared.registerForRemoteNotifications()
        }
        canAskForNotifications = false
    }

    func sendMood(_ emoji: String, note: String) async -> Bool {
        do {
            try await API.sendMood(emoji, note: note)
            sharedDefaults.set(emoji, forKey: "myMood")
            sharedDefaults.set(Date.now, forKey: "myMoodAt")
            sentCount += 1
            return true
        } catch {
            alert = describe(error)
            return false
        }
    }

    func sendPhoto(_ data: Data) async {
        sendingPhoto = true
        defer { sendingPhoto = false }
        do {
            guard let jpeg = uploadJPEG(data) else { throw API.Failure(errorDescription: "That file isn't a photo Complice can read.") }
            try await API.sendPhoto(jpeg: jpeg)
            sentCount += 1
        } catch {
            alert = describe(error)
        }
        await refresh()
    }

    /// The server deletes the photo as it hands it over: this works once.
    func open(_ photo: PhotoInfo) async -> UIImage? {
        defer { Task { await refresh() } }
        do {
            guard let image = UIImage(data: try await API.openPhoto(photo.id)) else {
                alert = "That photo couldn't be shown."
                return nil
            }
            return image
        } catch {
            alert = describe(error)
            return nil
        }
    }

    private func describe(_ error: Error) -> String {
        let offline: Set<URLError.Code> = [.cannotFindHost, .cannotConnectToHost, .timedOut, .notConnectedToInternet, .networkConnectionLost]
        if let error = error as? URLError, offline.contains(error.code) {
            return "Can't reach Complice. Check that Tailscale is connected."
        }
        return error.localizedDescription
    }
}

/// Inline notice for refresh failures, shown at the top of both tabs.
struct ConnectionNotice: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let problem = model.connectionProblem {
            Section {
                Label(problem, systemImage: "wifi.exclamationmark")
                    .foregroundStyle(.orange)
            }
        }
    }
}

struct SettingsButton: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Button("Settings", systemImage: "gearshape") { model.showSettings = true }
    }
}
