public struct VideoSeek {
    public struct Request: Equatable, Sendable {
        public let seconds: Double
        fileprivate let number: UInt64
        fileprivate let started: Double
    }

    public private(set) var target: Double?
    private var active: Request?
    private var number: UInt64 = 0

    public init() {}

    // Keep one request in flight. Untagged engine reports can only acknowledge that request.
    public mutating func request(_ seconds: Double, at now: Double) -> Request? {
        target = seconds
        return active == nil ? start(seconds, at: now) : nil
    }

    public mutating func complete(_ request: Request, at now: Double) -> Request? {
        guard active == request else { return nil }
        active = nil
        if let target, target != request.seconds {
            return start(target, at: now)
        }
        target = nil
        return nil
    }

    public mutating func observe(_ seconds: Double, at now: Double, playing: Bool, rate: Double = 1) -> Request? {
        guard let active else { return nil }
        let age = now - active.started
        let delta = seconds - active.seconds
        let seekTolerance = 0.08
        let ahead = playing ? min(age, 0.65) * rate + seekTolerance : seekTolerance
        // A seek that an engine cannot complete must eventually return to its actual position.
        guard (-seekTolerance...ahead).contains(delta) || age >= 1.5 else { return nil }
        return complete(active, at: now)
    }

    public mutating func reset() {
        active = nil
        target = nil
    }

    private mutating func start(_ seconds: Double, at now: Double) -> Request {
        number += 1
        let request = Request(seconds: seconds, number: number, started: now)
        active = request
        return request
    }
}
