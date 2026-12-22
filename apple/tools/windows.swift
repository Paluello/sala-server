import CoreGraphics
import Foundation

// The windows of one process, for the screenshots of the Mac app: number, size and name, the biggest first.
let pid = Int(CommandLine.arguments[1])!
let all = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? []
let mine = all.filter { $0[kCGWindowOwnerPID as String] as? Int == pid }.map { window -> (Int, Double, String) in
    let bounds = window[kCGWindowBounds as String] as? [String: Double] ?? [:]
    let w = bounds["Width"] ?? 0, h = bounds["Height"] ?? 0
    return (window[kCGWindowNumber as String] as? Int ?? 0, w * h,
            "\(Int(w))x\(Int(h)) livello \(window[kCGWindowLayer as String] ?? "") visibile \(window[kCGWindowIsOnscreen as String] ?? 0) \(window[kCGWindowName as String] ?? "")")
}
for (number, _, text) in mine.sorted(by: { $0.1 > $1.1 }) { print(number, text) }
