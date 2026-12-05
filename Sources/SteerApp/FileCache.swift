import Foundation
import os

/// A board file parsed once per change on disk (its modification date and size), not on every draw.
/// Reading and parsing requests.json / tasks.json on each app change made every redraw of the board pay for it.
enum FileCache {
    private final class Box: @unchecked Sendable { let stamp: String; let v: Any; init(_ s: String, _ v: Any) { stamp = s; self.v = v } }
    private static let store = OSAllocatedUnfairLock(initialState: [String: Box]())

    static func stamp(_ path: String) -> String {
        let a = try? FileManager.default.attributesOfItem(atPath: path)
        return "\((a?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)|\((a?[.size] as? NSNumber)?.intValue ?? -1)"
    }
    static func get<T>(_ path: String, _ kind: String, _ make: () -> T) -> T {
        let key = kind + "|" + path, s = stamp(path)
        if let hit = store.withLock({ $0[key] }), hit.stamp == s, let v = hit.v as? T { return v }
        let v = make()
        let box = Box(s, v)
        store.withLock { $0[key] = box }
        return v
    }
}
