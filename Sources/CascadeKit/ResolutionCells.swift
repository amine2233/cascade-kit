import Dispatch
import Foundation
import Synchronization

struct ResolutionID: Hashable {
    let container: ObjectIdentifier
    let key: ObjectIdentifier
}

/// Factories are synchronous: their resolution path belongs to the calling
/// thread, not an unstructured Task a factory might launch for later work.
/// Thread-local state is removed when the outermost resolution returns.
private final class ResolutionPath {
    var cell: ObjectIdentifier?
    var active = Set<ResolutionID>()

    private static let threadKey = "CascadeKit.ResolutionPath"

    static func withCurrent<R>(_ operation: (ResolutionPath) -> R) -> R {
        let dictionary = Thread.current.threadDictionary
        if let current = dictionary[threadKey] as? ResolutionPath {
            return operation(current)
        }

        let current = ResolutionPath()
        dictionary[threadKey] = current
        defer { dictionary.removeObject(forKey: threadKey) }
        return operation(current)
    }
}

/// Detects recursive resolution even for transient and uncached values.
enum ResolutionStack {
    static func withResolution<R>(
        _ id: ResolutionID,
        keyName: @autoclosure () -> String,
        operation: () -> R
    ) -> R {
        ResolutionPath.withCurrent { path in
            guard path.active.insert(id).inserted else {
                fatalError("Recursive resolution of \(keyName()).")
            }

            defer { path.active.remove(id) }
            return operation()
        }
    }
}

/// Shared by container and default cells. A synchronous factory has at most
/// one outstanding nested cell resolution, so each node has at most one edge.
/// The graph mutex protects only edge insertion/removal and cycle traversal.
private enum CellGraph {
    private static let edges = Mutex<[ObjectIdentifier: ObjectIdentifier]>([:])

    static func withEdge<R>(
        to target: ObjectIdentifier,
        keyName: () -> String,
        operation: () -> R
    ) -> R {
        ResolutionPath.withCurrent { path in
            guard let source = path.cell else { return operation() }
            guard source != target else {
                fatalError("Recursive resolution of \(keyName()).")
            }

            edges.withLock { graph in
                var node: ObjectIdentifier? = target
                while let current = node {
                    guard current != source else {
                        fatalError("Cyclic dependency factory resolution.")
                    }

                    node = graph[current]
                }
                graph[source] = target
            }
            defer { edges.withLock { $0[source] = nil } }
            return operation()
        }
    }

    static func build<R>(cell: ObjectIdentifier, operation: () -> R) -> R {
        ResolutionPath.withCurrent { path in
            let previous = path.cell
            path.cell = cell
            defer { path.cell = previous }
            return operation()
        }
    }
}

/// Exactly-once synchronous construction. Only cell state is protected by its
/// mutex; construction and waiting both happen outside it.
final class OnceCell<Value: Sendable>: Sendable {
    private enum State: Sendable {
        case empty
        case building(DispatchGroup)
        case ready(Value)
        case retired
    }

    private enum Action {
        case build(DispatchGroup)
        case wait(DispatchGroup)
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
        state.withLock { state in
            switch state {
            case .empty:
                let group = DispatchGroup()
                group.enter()
                state = .building(group)
                return .build(group)
            case let .building(group):
                return .wait(group)
            case let .ready(value):
                return .returnValue(value)
            case .retired:
                fatalError("Cannot resolve a retired registration.")
            }
        }
    }

    func value(keyName: @autoclosure () -> String, build: () -> Value) -> Value {
        if let cached { return cached }

        let id = ObjectIdentifier(self)
        return CellGraph.withEdge(to: id, keyName: keyName) {
            switch nextAction() {
            case let .returnValue(value):
                return value
            case let .wait(group):
                group.wait()
                guard let cached else { fatalError("Dependency cell did not publish its value.") }

                return cached
            case let .build(group):
                let created = CellGraph.build(cell: id, operation: build)
                state.withLock { $0 = .ready(created) }
                group.leave()
                return created
            }
        }
    }
}
