import Foundation
import SystemConfiguration

public protocol NetworkChangeMonitoring: Sendable {
    func events() -> AsyncStream<Void>
}

public final class SCDynamicStoreMonitor: NetworkChangeMonitoring, Sendable {
    public static let watchedPatterns: [String] = [
        "State:/Network/Interface/.*/Link",
        "State:/Network/Interface/.*/IPv4",
        "State:/Network/Global/IPv4",
        "Setup:/Network/Global/IPv4",
        "Setup:/Network/Service/.*/IPv4",
        "Setup:/"
    ]

    public let debounceInterval: TimeInterval

    public init(debounceInterval: TimeInterval = 0.35) {
        self.debounceInterval = debounceInterval
    }

    public func events() -> AsyncStream<Void> {
        let subscription = StreamSubscription(
            patterns: Self.watchedPatterns,
            debounceInterval: debounceInterval
        )
        return AsyncStream { continuation in
            continuation.onTermination = { _ in
                subscription.stop()
            }
            subscription.start(continuation: continuation)
        }
    }
}

/// Thread-safety invariant: all mutable state (`store`, `debounceWorkItem`, `continuation`, `isStopped`)
/// is accessed exclusively on `queue`, which is also the dispatch queue assigned to `SCDynamicStore`.
private final class StreamSubscription: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.netset.scdynamicstore.monitor", qos: .utility)
    private let patterns: [String]
    private let debounceInterval: TimeInterval

    private var store: SCDynamicStore?
    private var debounceWorkItem: DispatchWorkItem?
    private var continuation: AsyncStream<Void>.Continuation?
    private var isStopped = false

    init(patterns: [String], debounceInterval: TimeInterval) {
        self.patterns = patterns
        self.debounceInterval = debounceInterval
    }

    func start(continuation: AsyncStream<Void>.Continuation) {
        queue.async {
            guard !self.isStopped else {
                continuation.finish()
                return
            }

            self.continuation = continuation

            var context = SCDynamicStoreContext(
                version: 0,
                info: Unmanaged.passUnretained(self).toOpaque(),
                retain: { info in
                    _ = Unmanaged<StreamSubscription>.fromOpaque(info).retain()
                    return info
                },
                release: { info in
                    Unmanaged<StreamSubscription>.fromOpaque(info).release()
                },
                copyDescription: nil
            )

            let callback: SCDynamicStoreCallBack = { _, _, info in
                guard let info else { return }
                let subscription = Unmanaged<StreamSubscription>.fromOpaque(info).takeUnretainedValue()
                subscription.scheduleDebouncedEmit()
            }

            guard let dynamicStore = SCDynamicStoreCreate(
                nil,
                "com.netset.dynamicstore" as CFString,
                callback,
                &context
            ) else {
                self.continuation?.finish()
                self.continuation = nil
                self.isStopped = true
                return
            }

            let keysSet = SCDynamicStoreSetNotificationKeys(
                dynamicStore,
                nil,
                self.patterns as CFArray
            )
            let queueSet = SCDynamicStoreSetDispatchQueue(dynamicStore, self.queue)

            guard keysSet, queueSet else {
                SCDynamicStoreSetDispatchQueue(dynamicStore, nil)
                self.continuation?.finish()
                self.continuation = nil
                self.isStopped = true
                return
            }

            self.store = dynamicStore
        }
    }

    func stop() {
        queue.async {
            guard !self.isStopped else { return }
            self.isStopped = true

            self.debounceWorkItem?.cancel()
            self.debounceWorkItem = nil

            if let dynamicStore = self.store {
                SCDynamicStoreSetDispatchQueue(dynamicStore, nil)
                self.store = nil
            }

            self.continuation = nil
        }
    }

    private func scheduleDebouncedEmit() {
        guard !isStopped else { return }

        debounceWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            guard let self, !self.isStopped else { return }
            self.continuation?.yield(())
        }
        debounceWorkItem = workItem
        queue.asyncAfter(deadline: .now() + debounceInterval, execute: workItem)
    }
}
