import Synchronization

/// A continuation that several racers may try to resume, as when a result races a timeout:
/// the first to arrive resumes it and the rest are ignored.
nonisolated final class ResumeOnce<T: Sendable, Failure: Error>: Sendable {
    private let continuation: Mutex<CheckedContinuation<T, Failure>?>

    init(_ continuation: CheckedContinuation<T, Failure>) {
        self.continuation = Mutex(continuation)
    }

    func resume(with result: Result<T, Failure>) {
        continuation.withLock { continuation in
            continuation?.resume(with: result)
            continuation = nil
        }
    }
}

nonisolated extension ResumeOnce where Failure == Never {
    func resume(returning value: T) { resume(with: .success(value)) }
}
