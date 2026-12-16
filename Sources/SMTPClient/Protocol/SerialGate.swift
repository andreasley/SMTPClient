import NIOConcurrencyHelpers

/// Grants access to one caller at a time, in arrival order.
///
/// An actor alone does not provide this: it is re-entrant at every `await`,
/// so two concurrent `send` calls on the same client would interleave their
/// commands within a single SMTP transaction.
final class SerialGate: Sendable {

    private struct State {
        var isHeld = false
        var waiters: [CheckedContinuation<Void, Never>] = []
    }

    private let state = NIOLockedValueBox(State())

    /// Waits until the gate is free and takes it. Every call must be
    /// balanced by a call to ``release()``.
    func acquire() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let acquired = state.withLockedValue { state -> Bool in
                if state.isHeld {
                    state.waiters.append(continuation)
                    return false
                }
                state.isHeld = true
                return true
            }
            if acquired {
                continuation.resume()
            }
        }
    }

    /// Hands the gate to the longest-waiting caller, or frees it.
    func release() {
        let next = state.withLockedValue { state -> CheckedContinuation<Void, Never>? in
            if state.waiters.isEmpty {
                state.isHeld = false
                return nil
            }
            return state.waiters.removeFirst()
        }
        next?.resume()
    }
}
