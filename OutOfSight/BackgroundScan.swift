import BackgroundTasks
import Foundation

/// Asks iOS to let a scan carry on after you leave the app. iOS 26 and later show
/// its progress on screen, with a way to stop it. Earlier versions, and the
/// simulator, can't do this, so there the scan pauses until you come back.
@MainActor
final class BackgroundScan {
    static let shared = BackgroundScan()
    private static let identifier = "com.example.lasso.scan"

    /// iOS has given us the time.
    var started: () -> Void = {}
    /// iOS, or you, ended it early.
    var expired: () -> Void = {}

    private var task: BGTask?
    /// How far the bar has got, so it never goes backwards.
    private var furthest = 0.0
    var isRunning: Bool { task != nil }

    private init() {
        guard #available(iOS 26, *) else { return }
        // Registering twice makes iOS kill the app, so it's only ever done here.
        BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.identifier, using: .main) { task in
            MainActor.assumeIsolated { BackgroundScan.shared.begin(task) }
        }
    }

    /// Has to be called while the app is on screen.
    func request() {
        guard #available(iOS 26, *), task == nil else { return }
        // This can show on the lock screen, so it doesn't say what the app is looking for.
        let request = BGContinuedProcessingTaskRequest(identifier: Self.identifier, title: "Checking photos",
                                                       subtitle: "Getting started")
        do { try BGTaskScheduler.shared.submit(request) } catch { print("No background time: \(error)") }
    }

    private func begin(_ task: BGTask) {
        self.task = task
        furthest = 0
        task.expirationHandler = { Task { @MainActor in BackgroundScan.shared.expired() } }
        started()
    }

    /// iOS stops scans that look stuck, so this needs to be called often.
    /// `partly` is how much of the ones being checked right now is done, such as 1.5 photos' worth.
    func report(_ done: Int, partly: Double, of total: Int) {
        guard #available(iOS 26, *), let task = task as? BGContinuedProcessingTask else { return }
        furthest = min(max(furthest, Double(done) + partly), Double(max(total, 1)))
        task.progress.totalUnitCount = Int64(max(total, 1)) * 1000
        task.progress.completedUnitCount = Int64(furthest * 1000)
        if done.isMultiple(of: 10) { task.updateTitle("Checking photos", subtitle: "\(done.formatted()) of \(total.formatted())") }
    }

    func end(success: Bool) {
        if #available(iOS 26, *), task == nil { BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.identifier) }
        task?.setTaskCompleted(success: success)
        task = nil
    }
}

/// How far along each photo or video being checked is, from 0 to 1. One long video or slow
/// download can take a minute, and without this iOS sees no progress at all in that time.
final class PartDone: @unchecked Sendable {
    static let shared = PartDone()
    private let lock = NSLock()
    private var parts: [String: Double] = [:]

    var total: Double { lock.withLock { parts.values.reduce(0, +) } }
    func start(_ id: String) { lock.withLock { parts[id] = 0 } }
    func finish(_ id: String) { lock.withLock { parts[id] = nil } }

    /// Ignores anything not being scanned, and late news about something already finished.
    func update(_ id: String, _ part: Double) {
        lock.withLock { if let before = parts[id] { parts[id] = min(max(before, part), 1) } }
    }
}
