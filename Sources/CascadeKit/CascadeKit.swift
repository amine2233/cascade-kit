import Synchronization

// =============================================================================
// MARK: - Dependency registry (the @Dependency system)

// =============================================================================

/// Which set of default values resolution falls back to when a dependency has
/// not been explicitly overridden.
public enum DependencyContext: Sendable, Hashable {
    /// Production: uses `DependencyKey.liveValue`.
    case live
    /// SwiftUI previews: uses `DependencyKey.previewValue`.
    case preview
    /// Tests: uses `DependencyKey.testValue` (typically a mock or a failing stub).
    case test
}

/// A key describing one dependency, along with the value used when nobody has
/// overridden it.
///
/// `liveValue` is the lazy "factory": it is built **once per process** the first
/// time the dependency is resolved without an override, then cached. `testValue`
/// and `previewValue` default to `liveValue` but can be specialised — e.g. point
/// `testValue` at an unimplemented stub that fails the test if it is ever called
/// unexpectedly.
public protocol DependencyKey: StorageKey, Sendable {
    associatedtype Value: Sendable
    /// The value used in production (`.live` context). Built lazily, cached once.
    static var liveValue: Value { get }
    /// The value used in SwiftUI previews. Defaults to `liveValue`.
    static var previewValue: Value { get }
    /// The value used in tests. Defaults to `liveValue`.
    static var testValue: Value { get }
}

extension DependencyKey {
    /// The default preview implementation falls back to the live value.
    public static var previewValue: Value {
        liveValue
    }

    /// The default test implementation falls back to the live value.
    public static var testValue: Value {
        liveValue
    }
}

/// Process-wide cache for lazily-built default values, keyed by (key type, context).
private struct DefaultCacheKey: Hashable {
    let id: ObjectIdentifier
    let context: DependencyContext
}

/// Lazily-built default values, one build-once cell per (key, context).
private final class DefaultCells: Sendable {
    private let cells = Mutex<[DefaultCacheKey: any Sendable]>([:])

    func value<V: Sendable>(
        for key: DefaultCacheKey,
        keyName: @autoclosure () -> String,
        build: () -> V
    ) -> V {
        let cell = cells.withLock { cells -> OnceCell<V> in
            if let existing = cells[key] as? OnceCell<V> {
                return existing
            }
            let created = OnceCell<V>()
            cells[key] = created
            return created
        }
        return cell.value(keyName: keyName(), build: build)
    }
}

private let _defaultCells = DefaultCells()

/// The current set of dependency values, propagated implicitly down the task
/// tree (this is `EnvironmentValues` for non-SwiftUI async code).
///
/// Resolution order for a given key:
///   1. An explicit override stored via `withDependencies`.
///   2. A registration on the bound `container`, if any.
///   3. Otherwise the context default (`liveValue`/`previewValue`/`testValue`),
///      built once for `.live`/`.preview` per process, and once per
///      `withTestDependencies` scope for `.test` (fresh on each read when
///      `context` is set to `.test` without that scope).
public struct DependencyValues: Sendable {
    /// The values in effect for the current task. Bound by `withDependencies`.
    @TaskLocal public static var current = DependencyValues()

    /// The fallback context for unoverridden keys. Defaults to `.live`.
    public var context: DependencyContext = .live

    /// A container consulted for keys that are not overridden. Registrations on
    /// it win over the context default.
    public var container: (any Container)?

    /// Explicit overrides, keyed on the dependency key's metatype.
    private var storage: [ObjectIdentifier: any Sendable] = [:]

    /// The `testValue` cache of the enclosing `withTestDependencies` scope.
    private var testDefaults: DefaultCells?

    public init() {}

    /// Starts a new `.test` scope: unoverridden `testValue`s are built once per
    /// scope, so a stateful stub keeps its state across reads.
    mutating func beginTestScope() {
        context = .test
        container = nil
        testDefaults = DefaultCells()
    }

    /// Reads or writes the value for `key`.
    ///
    /// - Writing stores an explicit override (what `withDependencies` mutates).
    /// - Reading returns the override if present, else a container registration
    ///   or the context default. Cyclic factory resolution traps.
    public subscript<K: DependencyKey>(_ key: K.Type) -> K.Value {
        get {
            // An absent entry must not cast to a successful nil when
            // K.Value itself is Optional.
            if let stored = storage[ObjectIdentifier(key)], let override = stored as? K.Value {
                return override
            }
            if let found = container?.resolveIfRegistered(key) {
                return found
            }
            // Nothing registered: fall back to the context default.
            let cells: DefaultCells
            if context == .test {
                guard let testDefaults else {
                    let id = ResolutionID(
                        container: ObjectIdentifier(DependencyValues.self),
                        key: ObjectIdentifier(key)
                    )
                    return ResolutionStack.withResolution(id, keyName: String(describing: K.self)) {
                        Self.makeDefault(key, self.context)
                    }
                }

                cells = testDefaults
            } else {
                cells = _defaultCells
            }
            let cacheKey = DefaultCacheKey(id: ObjectIdentifier(key), context: context)
            let context = context
            return cells.value(for: cacheKey, keyName: String(describing: K.self)) {
                Self.makeDefault(key, context)
            }
        }
        set {
            storage[ObjectIdentifier(key)] = newValue
        }
    }

    private static func makeDefault<K: DependencyKey>(
        _ key: K.Type,
        _ context: DependencyContext
    ) -> K.Value {
        switch context {
        case .live: K.liveValue
        case .preview: K.previewValue
        case .test: K.testValue
        }
    }
}

/// Reads a dependency by key path, resolving against the current task-local
/// `DependencyValues` at the moment of access.
///
/// Because resolution happens on access (not on init), a value declared as a
/// stored property of a reducer picks up whatever override is bound when the
/// reducer actually runs — which is exactly what makes test overrides work.
///
///     struct AppReducer {
///         @Dependency(\.apiClient) var apiClient
///         // ...
///     }
@propertyWrapper
public struct Dependency<Value: Sendable>: Sendable {
    /// A `Sendable`-constrained key path. Literal key paths (e.g. `\.apiClient`)
    /// are `Sendable` because they capture nothing non-`Sendable`, so call sites
    /// are unchanged. This is what lets `Dependency` conform to `Sendable` and
    /// therefore be stored in a `Sendable` reducer.
    private let keyPath: any KeyPath<DependencyValues, Value> & Sendable

    /// Creates a dependency reference for the given key path.
    public init(_ keyPath: any KeyPath<DependencyValues, Value> & Sendable) {
        self.keyPath = keyPath
    }

    /// The resolved value from the current dependency context.
    public var wrappedValue: Value {
        DependencyValues.current[keyPath: keyPath]
    }
}

// =============================================================================
// MARK: - withDependencies (scoping & test sugar)

// =============================================================================

/// Runs `operation` with a modified copy of the current dependencies.
///
/// The current values are copied, handed to `mutate` for adjustment, then bound
/// for the dynamic extent of `operation`. The binding ends automatically when
/// `operation` returns or throws — there is no teardown to forget.
///
///     withDependencies {
///         $0.apiClient = .mock(user: .stub)
///     } operation: {
///         // code here sees the mock
///     }
@discardableResult
public func withDependencies<R>(
    _ mutate: (inout DependencyValues) -> Void,
    operation: () throws -> R
) rethrows -> R {
    var values = DependencyValues.current
    mutate(&values)
    return try DependencyValues.$current.withValue(values) {
        try operation()
    }
}

/// Async overload of `withDependencies`. `operation` runs on the caller's actor.
@discardableResult
public func withDependencies<R>(
    isolation: isolated (any Actor)? = #isolation,
    _ mutate: (inout DependencyValues) -> Void,
    operation: () async throws -> R
) async rethrows -> R {
    var values = DependencyValues.current
    mutate(&values)
    return try await bind(values, isolation: isolation, operation: operation)
}

/// Binds `values` for the async `operation`, which keeps the caller's actor.
/// Swift 6.4 deprecates the `isolation:` overload of `withValue` because its
/// default already runs on the caller's context.
private func bind<R>(
    _ values: DependencyValues,
    isolation: isolated (any Actor)?,
    operation: () async throws -> R
) async rethrows -> R {
#if compiler(>=6.4)
    try await DependencyValues.$current.withValue(values) {
        try await operation()
    }
#else
    try await DependencyValues.$current.withValue(values, operation: operation, isolation: isolation)
#endif
}

/// Test-focused sugar: switches the context to `.test` (so unoverridden keys
/// resolve to their `testValue`), unbinds any inherited container, then applies
/// any explicit overrides. Bind a container inside `mutate` to opt back in.
///
///     await withTestDependencies {
///         $0.apiClient = .mock(user: .stub)
///     } operation: {
///         // unoverridden deps use their testValue; apiClient is the mock
///     }
@discardableResult
public func withTestDependencies<R>(
    isolation: isolated (any Actor)? = #isolation,
    _ mutate: (inout DependencyValues) -> Void = { _ in },
    operation: () async throws -> R
) async rethrows -> R {
    try await withDependencies(isolation: isolation) {
        $0.beginTestScope()
        mutate(&$0)
    } operation: {
        try await operation()
    }
}

/// Synchronous variant of `withTestDependencies`, for non-async reducers.
@discardableResult
public func withTestDependencies<R>(
    _ mutate: (inout DependencyValues) -> Void = { _ in },
    operation: () throws -> R
) rethrows -> R {
    try withDependencies {
        $0.beginTestScope()
        mutate(&$0)
    } operation: {
        try operation()
    }
}

/// The module's only error type.
public enum CascadeKitError: Error, Sendable, Equatable {
    /// No factory is registered for the named service key on the container or its parents.
    case serviceNotRegistered(String)
}
