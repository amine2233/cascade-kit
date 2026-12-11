import Dispatch
import Synchronization

/// A wait graph shared by default and singleton cells. Edges exist only
/// during synchronous nested resolution, including waits on other threads.
private enum CellGraph {
    @TaskLocal static var current: ObjectIdentifier?
    static let edges = Mutex<[ObjectIdentifier: [ObjectIdentifier: Int]]>([:])

    static func withEdge<R>(to target: ObjectIdentifier, operation: () -> R) -> R {
        guard let source = current else { return operation() }

        edges.withLock { graph in
            var pending = [target]
            var visited = Set<ObjectIdentifier>()
            while let node = pending.popLast() {
                guard node != source else { fatalError("Cyclic dependency factory resolution.") }

                if visited.insert(node).inserted, let outgoing = graph[node] {
                    pending.append(contentsOf: outgoing.keys)
                }
            }
            graph[source, default: [:]][target, default: 0] += 1
        }
        defer {
            edges.withLock { graph in
                if let count = graph[source]?[target], count > 1 {
                    graph[source]?[target] = count - 1
                } else {
                    graph[source]?[target] = nil
                    if graph[source]?.isEmpty == true { graph[source] = nil }
                }
            }
        }
        return operation()
    }
}

/// Builds exactly once without executing a factory under a mutex.
final class OnceCell<Value: Sendable>: Sendable {
    private enum State: Sendable {
        case empty
        case building([DispatchSemaphore])
        case ready(Value)
        case retired
    }

    private enum Action {
        case build
        case wait(DispatchSemaphore)
        case returnValue(Value)
    }

    private let state = Mutex<State>(.empty)

    var cached: Value? {
        state.withLock {
            if case let .ready(value) = $0 { return value }
            return nil
        }
    }

    func retire() -> Value? {
        state.withLock { state in
            switch state {
            case .building:
                fatalError("Container shutdown or replacement requires quiescent resolution.")
            case let .ready(value):
                state = .retired
                return value
            case .empty, .retired:
                state = .retired
                return nil
            }
        }
    }

    private func nextAction() -> Action {
        state.withLock { state -> Action in
            switch state {
            case .empty:
                state = .building([])
                return .build
            case let .building(waiters):
                let waiter = DispatchSemaphore(value: 0)
                state = .building(waiters + [waiter])
                return .wait(waiter)
            case let .ready(value):
                return .returnValue(value)
            case .retired:
                fatalError("Cannot resolve a retired registration.")
            }
        }
    }

    func value(build: () -> Value) -> Value {
        if let cached { return cached }
        let id = ObjectIdentifier(self)
        return CellGraph.withEdge(to: id) {
            let action = nextAction()
            switch action {
            case let .returnValue(value): return value
            case let .wait(waiter):
                waiter.wait()
                guard let cached else { fatalError("Dependency cell did not publish its value.") }

                return cached
            case .build:
                let created = CellGraph.$current.withValue(id, operation: build)
                let waiters = state.withLock { state -> [DispatchSemaphore] in
                    guard case let .building(waiters) = state else {
                        fatalError("Invalid dependency cell state.")
                    }

                    state = .ready(created)
                    return waiters
                }
                for waiter in waiters {
                    waiter.signal()
                }
                return created
            }
        }
    }
}

struct ResolutionID: Hashable {
    let container: ObjectIdentifier
    let key: ObjectIdentifier
}

/// The (container, key) factories currently running on this task, so a factory
/// that resolves its own key fails fast instead of overflowing the stack.
enum ResolutionStack {
    @TaskLocal static var active: Set<ResolutionID> = []
}
