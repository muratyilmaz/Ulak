import Foundation
import UlakCore

struct RetryTiming: Sendable {
    var now: @Sendable () -> Date = { Date() }
    var jitter: @Sendable () -> Double = { Double.random(in: 0.5...1.5) }
    var sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
}

enum RetryDecision {
    // Keep clock arithmetic and conversion to signed nanoseconds in range.
    private static let maximumDelay = Duration.seconds(Int64.max / 1_000_000_000)

    static func isSafe(_ method: HTTPMethod) -> Bool {
        switch method {
        case .get, .head, .options: true
        case .post, .put, .patch, .delete: false
        }
    }

    static func delay(for context: RetryContext, policy: RetryPolicy, now: Date, jitter: Double) -> Duration? {
        switch context.outcome {
        case .status(408), .status(429), .status(500), .status(502), .status(503), .status(504),
             .failure(.connectivity(.timeout)), .failure(.connectivity(.connectionLost)):
            break
        default: return nil
        }

        let count = context.retryCount
        guard count >= 0, count < Int.max - 1 else { return nil }
        let delay: Duration
        switch policy {
        case .never:
            return nil
        case .automatic:
            guard isSafe(context.method), count < 2, (0.5...1.5).contains(jitter) else { return nil }
            delay = .seconds(Double(count + 1) * jitter)
        case .fixed(let limit, let interval):
            guard count < limit else { return nil }
            delay = interval
        case .exponentialBackoff(let limit, let initial, let multiplier):
            guard count < limit, initial >= .zero, initial <= maximumDelay,
                  multiplier.isFinite, multiplier > 0 else { return nil }
            let seconds = (initial / .seconds(1)) * pow(multiplier, Double(count))
            guard seconds.isFinite, seconds <= maximumDelay / .seconds(1) else { return nil }
            delay = .seconds(seconds)
        case .custom(let limit, let decide):
            guard count < limit, let interval = decide(context) else { return nil }
            delay = interval
        }
        guard delay >= .zero, delay <= maximumDelay else { return nil }
        guard let header = context.retryAfter else { return delay }
        guard let minimum = serverDelay(header, now: now) else { return nil }
        return max(minimum, delay)
    }

    // Invalid fields impose no minimum. An unrepresentable minimum forbids an early replay.
    private static func serverDelay(_ header: String, now: Date) -> Duration? {
        let value = header.trimmingCharacters(in: .whitespaces)
        guard !value.isEmpty else { return .zero }
        if value.utf8.allSatisfy({ (48...57).contains($0) }) {
            guard let seconds = Int64(value), Duration.seconds(seconds) <= maximumDelay else { return nil }
            return .seconds(seconds)
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        let date: Date
        if value.contains("-") {
            // RFC 850 uses two-digit years. Beyond the 50-year cutoff the
            // matching year belongs to the previous century, so no delay is due.
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = formatter.timeZone
            guard let limit = calendar.date(byAdding: .year, value: 50, to: now),
                  let start = calendar.dateInterval(of: .year, for: limit)?.start else { return .zero }
            formatter.twoDigitStartDate = calendar.date(byAdding: .year, value: -99, to: start)
            formatter.dateFormat = "EEEE, dd-MMM-yy HH:mm:ss 'GMT'"
            guard let parsed = formatter.date(from: value), parsed <= limit else { return .zero }
            date = parsed
        } else {
            formatter.dateFormat = value.contains(",") ? "EEE, dd MMM yyyy HH:mm:ss 'GMT'" : "EEE MMM d HH:mm:ss yyyy"
            guard let parsed = formatter.date(from: value) else { return .zero }
            date = parsed
        }
        let seconds = date.timeIntervalSince(now)
        guard seconds.isFinite, seconds <= maximumDelay / .seconds(1) else { return nil }
        return .seconds(max(seconds, 0))
    }
}
