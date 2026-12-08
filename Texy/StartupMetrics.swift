import Foundation
import os

enum StartupMetrics {
    private static let log = OSLog(subsystem: "dk.enhance-it.texy", category: "startup")
    private static let launchID = OSSignpostID(log: log)

    /// Process start time as recorded by the kernel.
    static func processStartTime() -> Date {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        let result = mib.withUnsafeMutableBufferPointer {
            sysctl($0.baseAddress, UInt32($0.count), &info, &size, nil, 0)
        }
        guard result == 0 else { return Date() }
        let tv = info.kp_proc.p_starttime
        return Date(timeIntervalSince1970: TimeInterval(tv.tv_sec) + TimeInterval(tv.tv_usec) / 1_000_000)
    }

    /// Call first thing in main.swift: opens the "launch" signpost interval.
    static func beginLaunch() {
        os_signpost(.begin, log: log, name: "launch", signpostID: launchID)
    }

    /// Call once the first frame has been committed.
    static func firstFrameDrawn() {
        os_signpost(.event, log: log, name: "first-frame")
        os_signpost(.end, log: log, name: "launch", signpostID: launchID)
        if CommandLine.arguments.contains("--measure-startup") {
            let ms = Int(Date().timeIntervalSince(processStartTime()) * 1000)
            print("startup_ms=\(ms)")
            fflush(stdout)
            exit(0)
        }
    }
}
