import Foundation

enum Log {
    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()
    private static let lock = NSLock()

    static func info(_ message: @autoclosure () -> String) {
        let line = "\(formatter.string(from: Date())) \(message())"
        lock.lock()
        print(line)
        fflush(stdout)
        lock.unlock()
    }
}

/// Host clock in microseconds (same clock as ScreenCaptureKit presentation timestamps).
@inline(__always)
func hostMicros() -> UInt64 {
    let t = CMClockGetTime(CMClockGetHostTimeClock())
    return UInt64(max(0, CMTimeGetSeconds(t)) * 1_000_000)
}

import CoreMedia
