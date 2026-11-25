import Foundation
import Observation

/**
 * Works through a batch of unfollows or follower removals one person at a
 * time, waiting as the safety preset says between them, and stops at the
 * first sign the platform is unhappy (a rate limit, a block, a check).
 */
@MainActor
@Observable
final class BatchRunner {
    struct Job: Identifiable, Equatable {
        let id = UUID()
        let action: BatchAction
        let accountID: String
        let platform: Platform
        let users: [SocialUser]
        /** Left out because the day's limit was reached. */
        let leftForTomorrow: Int
    }

    struct Failure: Identifiable, Equatable {
        let id = UUID()
        let user: SocialUser
        let message: String
    }

    enum State: Equatable {
        case idle
        case working
        case waiting(until: Date)
        case finished
        case stopped(String)
    }

    private(set) var job: Job?
    private(set) var state: State = .idle
    private(set) var current: SocialUser?
    private(set) var done: [SocialUser] = []
    private(set) var failures: [Failure] = []

    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private let sleep: Sleeper

    init(sleep: @escaping Sleeper = realSleeper) {
        self.sleep = sleep
    }

    var isActive: Bool {
        switch state {
        case .working, .waiting: return true
        default: return false
        }
    }

    var processed: Int { done.count + failures.count }

    var fraction: Double {
        guard let job, !job.users.isEmpty else { return 0 }
        return Double(processed) / Double(job.users.count)
    }

    /**
     * Starts a batch. `onDone` runs after each success (to update the lists
     * and the day's count); `onFinish` runs once at the end with the session's
     * cookies as they now stand.
     */
    func start(
        _ job: Job,
        client: SocialClient,
        policy: ThrottlePolicy,
        onDone: @escaping @MainActor (SocialUser) -> Void,
        onFinish: @escaping @MainActor ([String: String], SocialError?) -> Void
    ) {
        guard !isActive else { return }
        self.job = job
        done = []
        failures = []
        current = nil
        state = .working
        let sleep = self.sleep
        task = Task { [weak self] in
            var stopError: SocialError?
            // Failures in a row: past a few, the problem isn't the people but the request.
            var streak = 0
            for (index, user) in job.users.enumerated() {
                guard let self, !Task.isCancelled else { break }
                self.current = user
                self.state = .working
                do {
                    try await client.perform(job.action, on: user)
                    self.done.append(user)
                    streak = 0
                    onDone(user)
                } catch let error as SocialError {
                    self.failures.append(Failure(user: user, message: error.localizedDescription))
                    if error.stopsBatch {
                        stopError = error
                        break
                    }
                    streak += 1
                    if (self.done.isEmpty && streak >= 3) || streak >= 5 {
                        stopError = .actionFailed("Stopped after \(streak) in a row didn't work, so as not to keep sending requests that fail. \(error.localizedDescription)")
                        break
                    }
                } catch is CancellationError {
                    break
                } catch {
                    self.failures.append(Failure(user: user, message: error.localizedDescription))
                }
                guard index < job.users.count - 1, !Task.isCancelled else { continue }
                let wait = policy.wait(afterAction: index + 1)
                self.state = .waiting(until: Date().addingTimeInterval(wait))
                do {
                    try await sleep(wait)
                } catch {
                    break
                }
            }
            guard let self else { return }
            self.current = nil
            let total = job.users.count
            if let stopError {
                self.state = .stopped(stopError.localizedDescription)
            } else if self.processed < total {
                self.state = .stopped("Stopped after \(self.done.count) of \(total).")
            } else {
                self.state = .finished
            }
            onFinish(client.cookies, stopError)
        }
    }

    func stop() {
        task?.cancel()
    }

    /** Clears a finished batch so its sheet goes away. */
    func dismiss() {
        guard !isActive else { return }
        job = nil
        state = .idle
        current = nil
        done = []
        failures = []
        task = nil
    }
}
