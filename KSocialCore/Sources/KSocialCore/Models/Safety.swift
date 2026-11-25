import Foundation

/**
 * How fast a batch goes. Instagram and X both watch for bursts of unfollows
 * and answer with "Try again later" blocks that can last days, so a batch
 * waits a random while between people, rests after every few, and stops for
 * the day at a limit.
 */
enum SafetyPreset: String, CaseIterable, Codable, Identifiable, Sendable {
    case careful
    case balanced
    case fast

    var id: String { rawValue }

    var title: String {
        switch self {
        case .careful: return "Careful"
        case .balanced: return "Balanced"
        case .fast: return "Fast"
        }
    }

    var policy: ThrottlePolicy {
        switch self {
        case .careful:
            return ThrottlePolicy(delay: 30...60, burstSize: 10, burstPause: 480...720, dailyLimit: 100)
        case .balanced:
            return ThrottlePolicy(delay: 15...30, burstSize: 15, burstPause: 180...360, dailyLimit: 200)
        case .fast:
            return ThrottlePolicy(delay: 6...12, burstSize: 25, burstPause: 60...120, dailyLimit: 400)
        }
    }

    var summary: String {
        let p = policy
        func s(_ r: ClosedRange<Double>) -> String { "\(Int(r.lowerBound))–\(Int(r.upperBound)) s" }
        func m(_ r: ClosedRange<Double>) -> String { "\(Int(r.lowerBound / 60))–\(Int(r.upperBound / 60)) min" }
        var text = "Waits \(s(p.delay)) between people, rests \(m(p.burstPause)) after every \(p.burstSize), and stops at \(p.dailyLimit) a day per account."
        if self == .fast { text += " More likely to trigger a temporary block." }
        return text
    }
}

struct ThrottlePolicy: Codable, Equatable, Sendable {
    var delay: ClosedRange<Double>
    var burstSize: Int
    var burstPause: ClosedRange<Double>
    var dailyLimit: Int

    /** The wait after the n-th action (counting from 1) of a batch. */
    func wait(afterAction n: Int) -> TimeInterval {
        if burstSize > 0 && n % burstSize == 0 { return randomDelay(burstPause) }
        return randomDelay(delay)
    }
}

/** How many actions each account has taken today, so the daily limit holds across batches and restarts. */
struct DailyLedger: Codable, Equatable, Sendable {
    var day: String = ""
    var counts: [String: Int] = [:]

    static func dayKey(_ date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    func count(for accountID: String, on date: Date = Date()) -> Int {
        day == Self.dayKey(date) ? counts[accountID, default: 0] : 0
    }

    func remaining(for accountID: String, limit: Int, on date: Date = Date()) -> Int {
        max(0, limit - count(for: accountID, on: date))
    }

    mutating func record(_ accountID: String, on date: Date = Date()) {
        let key = Self.dayKey(date)
        if day != key {
            day = key
            counts = [:]
        }
        counts[accountID, default: 0] += 1
    }
}
