import Synchronization

// =============================================================================
// MARK: - Type-keyed ServiceStorage (the shared primitive)

// =============================================================================

/// A marker protocol that binds a *key type* to a *value type*.
///
/// Conforming types are never instantiated; they exist purely as compile-time
/// keys whose identity (`ObjectIdentifier(Self.self)`) indexes `ServiceStorage`.
public protocol StorageKey {
    /// The type of value stored under this key. Must be `Sendable` because
    /// stored values cross concurrency boundaries.
    associatedtype Value: Sendable
}

/// Type-erased box so a heterogeneous `ServiceStorage` can still run teardown logic.
private protocol AnyStorageValue: Sendable {
    var keyDescription: String { get }
    var registration: RegistrationMetadata? { get }
    func shutdown()
}

private struct StoredValue<T: Sendable>: AnyStorageValue {
    let keyDescription: String
    let registration: RegistrationMetadata?
    let value: T
    let onShutdown: (@Sendable (T) -> Void)?
    func shutdown() {
        onShutdown?(value)
    }
}

/// A thread-safe, type-keyed bag of values.
///
/// This is a reference type with value-by-key semantics: each `StorageKey`
/// addresses exactly one slot, and the key type guarantees the stored/retrieved
/// types match. It backs the Vapor-style `Container`. (The `@Dependency`
/// registry uses a separate, *value-typed* store — see `DependencyValues` —
/// because it needs copy semantics for scoped overriding.)
public final class ServiceStorage: Sendable {
    private let items = Mutex<[ObjectIdentifier: any AnyStorageValue]>([:])

    public init() {}

    /// Returns whether a value is registered for `key`.
    public func contains<Key: StorageKey>(_ key: Key.Type) -> Bool {
        items.withLock { $0[ObjectIdentifier(key)] != nil }
    }

    /// Returns the value stored under `key`, or `nil` if absent.
    public func get<Key: StorageKey>(_ key: Key.Type) -> Key.Value? {
        items.withLock { ($0[ObjectIdentifier(key)] as? StoredValue<Key.Value>)?.value }
    }

    /// Returns a snapshot of the key descriptions in this storage, in unspecified order.
    /// Descriptions are for diagnostics and need not be unique.
    public func registeredKeyDescriptions() -> [String] {
        items.withLock { $0.values.map(\.keyDescription) }
    }

    func registrationMetadata() -> [RegistrationMetadata] {
        items.withLock { $0.values.compactMap(\.registration) }
    }

    /// Stores `value` under `key`, replacing any previous value.
    ///
    /// - Parameter onShutdown: Optional cleanup run when the value is removed
    ///   or when `shutdownAll()` is called (e.g. closing a connection pool).
    ///
    /// The shutdown closure for a *replaced* or *removed* value runs **outside**
    /// the lock, so a closure that itself touches storage cannot deadlock.
    public func set<Key: StorageKey>(
        _ key: Key.Type,
        to value: Key.Value,
        onShutdown: (@Sendable (Key.Value) -> Void)? = nil
    ) {
        set(key, to: value, keyDescription: String(describing: key), onShutdown: onShutdown)
    }

    func set<Key: StorageKey>(
        _ key: Key.Type,
        to value: Key.Value,
        keyDescription: String,
        registration: RegistrationMetadata? = nil,
        onShutdown: (@Sendable (Key.Value) -> Void)?
    ) {
        let entry = StoredValue(
            keyDescription: keyDescription,
            registration: registration,
            value: value,
            onShutdown: onShutdown
        )
        replace(ObjectIdentifier(key), with: entry)
    }

    /// Removes the value under `key`, running its shutdown hook if it has one.
    public func removeValue<Key: StorageKey>(for key: Key.Type) {
        replace(ObjectIdentifier(key), with: nil)
    }

    private func replace(_ id: ObjectIdentifier, with new: (any AnyStorageValue)?) {
        let evicted: (any AnyStorageValue)? = items.withLock { items in
            let previous = items[id]
            items[id] = new
            return previous
        }
        evicted?.shutdown()
    }

    /// Runs every registered value's shutdown hook and empties the store.
    /// Hook order is unspecified.
    public func shutdownAll() {
        let all = items.withLock { items -> [any AnyStorageValue] in
            let values = Array(items.values)
            items.removeAll()
            return values
        }
        all.forEach { $0.shutdown() }
    }
}
