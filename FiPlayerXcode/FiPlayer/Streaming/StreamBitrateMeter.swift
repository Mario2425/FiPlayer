struct StreamBitrateMeter {
    private var samples: [(bytes: Int, seconds: Double)] = []
    private var bytes = 0
    private var seconds = 0.0
    private var sinceUpdate = 0.0
    private var hasPublished = false

    mutating func add(bytes count: Int, seconds duration: Double) -> Int? {
        guard count > 0, duration.isFinite, duration > 0 else { return nil }
        samples.append((count, duration))
        bytes += count
        seconds += duration
        sinceUpdate += duration
        while let first = samples.first, seconds - first.seconds >= 5 {
            bytes -= first.bytes
            seconds -= first.seconds
            samples.removeFirst()
        }
        guard sinceUpdate >= (hasPublished ? 1 : 0.3) else { return nil }
        hasPublished = true
        sinceUpdate = 0
        return Int((Double(bytes) * 8 / seconds / 1_000).rounded())
    }
}
