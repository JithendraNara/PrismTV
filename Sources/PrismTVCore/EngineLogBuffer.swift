import AetherEngine
import Foundation
import Synchronization

/// Thread-safe bounded ring buffer capturing diagnostic engine lines emitted from any queue.
public final class EngineLogBuffer: Sendable {
    private let storage = Mutex<[String]>([])
    private let capacity: Int

    public init(capacity: Int = 80) {
        self.capacity = max(1, capacity)
    }

    // EngineLog.handler is non-@Sendable and executes synchronously on background engine queues;
    // installing from a nonisolated context prevents @MainActor executor assertion traps.
    public nonisolated func installOnAetherEngine() {
        EngineLog.handler = { [weak self] line in
            self?.record(line)
        }
    }

    public nonisolated func record(_ line: String) {
        guard line.contains("[HLSIngest]")
            || line.contains("[AVIOReader]")
            || line.contains("[SWHost]")
            || line.contains("[AetherEngine]") else {
            return
        }
        storage.withLock { logs in
            logs.append(line)
            if logs.count > capacity {
                logs.removeFirst(logs.count - capacity)
            }
        }
    }

    public nonisolated func latestSummary(fallback: String) -> String {
        let lines = storage.withLock { Array($0.suffix(3)) }
        if lines.isEmpty { return fallback }
        return lines.joined(separator: " | ")
    }

    public nonisolated func snapshot() -> [String] {
        storage.withLock { $0 }
    }
}
