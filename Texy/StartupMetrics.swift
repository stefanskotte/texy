import AppKit
import Foundation
import os

enum StartupMetrics {
    private static let log = OSLog(subsystem: "dk.enhance-it.texy", category: "startup")
    private static let launchID = OSSignpostID(log: log)
    /// Uptime (CACurrentMediaTime) at the marks reported with --measure-startup.
    nonisolated(unsafe) private static var marks: [(name: String, time: CFTimeInterval)] = []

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
        mark("main")
        os_signpost(.begin, log: log, name: "launch", signpostID: launchID)
    }

    /// Records a named point of the launch for --measure-startup's breakdown (`main`, then whatever
    /// the app marks); costs one clock read.
    static func mark(_ name: String) {
        marks.append((name, CACurrentMediaTime()))
    }

    /// Waits until `hasDrawn` (the editor's first real draw) is true and Core Animation has
    /// committed that frame, then calls `firstFrameDrawn()` and then `afterFrame` (work deferred
    /// past first frame, e.g. building the menu bar). A one-shot run-loop observer runs after CA's
    /// own commit observer (order 2000000), then flushes explicitly to be sure the frame reached the
    /// render server. With --measure-startup the process exits before `afterFrame` runs.
    @MainActor
    static func stopAfterFirstFrame(hasDrawn: @escaping @MainActor () -> Bool,
                                    afterFrame: @escaping @MainActor () -> Void = {}) {
        var observer: CFRunLoopObserver?
        observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue,
                                                      true, 2_000_001) { obs, _ in
            MainActor.assumeIsolated {
                guard hasDrawn() else { return }
                CATransaction.flush()
                CFRunLoopObserverInvalidate(obs)
                firstFrameDrawn()
                afterFrame()
            }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    }

    /// Emits the signposts and, with --measure-startup, reports startup_ms (stdout, and appended to
    /// the file named by TEXY_STARTUP_LOG when set) and exits.
    static func firstFrameDrawn() {
        os_signpost(.event, log: log, name: "first-frame")
        os_signpost(.end, log: log, name: "launch", signpostID: launchID)
        if CommandLine.arguments.contains("--measure-startup") {
            let ms = Int(Date().timeIntervalSince(processStartTime()) * 1000)
            // Breakdown: process start → main (dyld, linked frameworks, static initializers), then
            // between the marks, then the last mark → first frame (milliseconds).
            let now = CACurrentMediaTime()
            let start = now - Date().timeIntervalSince(processStartTime())
            var previous = (name: "exec", time: start)
            var parts: [String] = []
            for m in marks + [(name: "frame", time: now)] {
                parts.append("\(previous.name)>\(m.name)=\(Int(((m.time - previous.time) * 1000).rounded()))")
                previous = m
            }
            print("startup_breakdown_ms " + parts.joined(separator: " "))
            let line = "startup_ms=\(ms)\n"
            print(line, terminator: "")
            fflush(stdout)
            if let path = ProcessInfo.processInfo.environment["TEXY_STARTUP_LOG"],
               let h = FileHandle(forWritingAtPath: path) ?? {
                   FileManager.default.createFile(atPath: path, contents: nil)
                   return FileHandle(forWritingAtPath: path)
               }() {
                h.seekToEndOfFile()
                h.write(Data(line.utf8))
                try? h.close()
            }
            exit(0)
        }
    }
}
