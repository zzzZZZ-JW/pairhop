import Dispatch

/// Request-owned one-shot timer for a field or connection read.
/// Each wakeup is explicitly armed on the service queue.
public final class ReadTimer {
    private let source: DispatchSourceTimer

    public init(queue: DispatchQueue, handler: @escaping () -> Void) {
        source = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
        source.setEventHandler(qos: .userInitiated, flags: .enforceQoS, handler: handler)
        source.activate()
    }

    public func arm(afterMS delay: Int) {
        source.schedule(deadline: .now() + .milliseconds(delay),
                        repeating: .never, leeway: .microseconds(500))
    }

    deinit { source.cancel() }
}
