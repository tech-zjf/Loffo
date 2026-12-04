import Darwin

struct PresentedLatencyClock {
    let numerator: UInt32
    let denominator: UInt32

    init?(numerator: UInt32, denominator: UInt32) {
        guard numerator > 0, denominator > 0 else { return nil }
        self.numerator = numerator
        self.denominator = denominator
    }

    init?() {
        var timebase = mach_timebase_info_data_t()
        guard mach_timebase_info(&timebase) == KERN_SUCCESS,
            let clock = Self(numerator: timebase.numer, denominator: timebase.denom)
        else { return nil }
        self = clock
    }

    func nanoseconds(forMachTicks ticks: UInt64) -> UInt64? {
        let wholeTicks = ticks / UInt64(denominator)
        let remainingTicks = ticks % UInt64(denominator)
        let whole = wholeTicks.multipliedReportingOverflow(by: UInt64(numerator))
        let remainder = remainingTicks.multipliedReportingOverflow(by: UInt64(numerator))
        guard !whole.overflow, !remainder.overflow else { return nil }
        let fractional = remainder.partialValue / UInt64(denominator)
        let result = whole.partialValue.addingReportingOverflow(fractional)
        return result.overflow ? nil : result.partialValue
    }
}
