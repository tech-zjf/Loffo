struct PresentedLatencyCadence: Equatable {
    let framesPerSecond: Double
    let frameIntervalNanoseconds: UInt64

    init?(refreshRate: Double) {
        guard refreshRate.isFinite, refreshRate > 0, refreshRate <= 1_000 else { return nil }
        let interval = 1_000_000_000 / refreshRate
        guard interval.isFinite, interval >= 1 else { return nil }
        framesPerSecond = refreshRate
        frameIntervalNanoseconds = UInt64(interval.rounded())
    }
}
