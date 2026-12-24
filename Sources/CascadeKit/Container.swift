// =============================================================================
// MARK: - Optional: Vapor-style scoped container (make / register)

// =============================================================================
//
// The explicit setup style. Use it when you need lazy factories with explicit
// singleton/transient scoping and an app→request fallback hierarchy. Bind a
// container with `withDependencies { $0.container = app }` and `@Dependency`
// resolves its registrations through the same keys.

/// A scope that owns a `ServiceStorage` and may delegate unresolved lookups upward.
public protocol Container: AnyObject, Sendable {
    /// This scope's storage (holds factories and cached singletons).
    var storage: ServiceStorage { get }
    /// The enclosing scope to fall back to (e.g. a request's application).
    var parent: (any Container)? { get }
    /// Resolves a registered service, or returns `nil`. A requirement (not just
    /// an extension method) so calls through `any Container` reach custom
    /// conformers; the default implementation walks `storage` then `parent`.
    func resolveIfRegistered<K: StorageKey>(_ key: K.Type) -> K.Value?
}

/// How long a service built by a `Factory` lives.
public enum ServiceLifetime: Sendable {
    /// One instance, built on first `make` and cached on the owning container.
    case singleton
    /// A fresh instance on every `make`.
    case transient
}

/// A lazy factory plus its lifetime.
public struct Factory<Service: Sendable>: Sendable {
    let lifetime: ServiceLifetime
    let build: @Sendable (any Container) -> Service
    let onShutdown: (@Sendable (Service) -> Void)?
}

/// One registration owns its singleton cell and cleanup hook.
private final class Registration<Value: Sendable>: Sendable {
    let factory: Factory<Value>
    let cell = OnceCell<Value>()

    init(factory: Factory<Value>) {
        self.factory = factory
    }

    func shutdown() {
        if let value = cell.retire() {
            factory.onShutdown?(value)
        }
    }
}

private struct FactoryKey<K: StorageKey>: StorageKey {
    typealias Value = Registration<K.Value>
}

#if compiler(>=6.2)
/// A storage key whose metatype can be used by a sendable typed factory.
public typealias FactoryRequirementKey = StorageKey & SendableMetatype
#else
/// A storage key used by a typed factory on toolchains without isolated conformances.
public typealias FactoryRequirementKey = StorageKey
#endif

extension Container {
    /// Registers a factory for a service (Vapor calls this `use`).
    /// Replacing a registration retires its initialized singleton and runs its
    /// shutdown hook, if any. Register and shut down only when resolution and
    /// use of the affected services are quiescent.
    ///
    ///     app.register(DatabaseKey.self) { _ in PostgresDatabase(url: url) }
    ///     app.register(UserRepoKey.self) { c in
    ///         SQLUserRepository(db: c.make(DatabaseKey.self))   // pulls a dep
    ///     }
    public func register<K: StorageKey>(
        _ key: K.Type,
        lifetime: ServiceLifetime = .singleton,
        onShutdown: (@Sendable (K.Value) -> Void)? = nil,
        _ build: @escaping @Sendable (any Container) -> K.Value
    ) {
        register(key, lifetime: lifetime, requires: nil, onShutdown: onShutdown, build)
    }

    /// Registers a factory with its direct, owner-relative container requirements.
    /// Requirements use the exact supplied metatypes.
    /// Pass `[]` for a known leaf, or `nil` if the requirements are unknown.
    public func register<K: StorageKey>(
        _ key: K.Type,
        lifetime: ServiceLifetime = .singleton,
        requires requiredKeys: [any StorageKey.Type]?,
        onShutdown: (@Sendable (K.Value) -> Void)? = nil,
        _ build: @escaping @Sendable (any Container) -> K.Value
    ) {
        let registration = Registration(factory: Factory(
            lifetime: lifetime,
            build: build,
            onShutdown: onShutdown
        ))
        storage.set(
            FactoryKey<K>.self,
            to: registration,
            keyDescription: String(describing: K.self),
            registration: RegistrationMetadata(
                key: K.self,
                serviceType: K.Value.self,
                lifetime: lifetime,
                hasShutdownHook: onShutdown != nil,
                requiredKeys: requiredKeys?.map { $0 as Any.Type }
            ),
            onShutdown: { $0.shutdown() }
        )
    }

    /// Registers a factory that receives the values of its declared requirements.
    /// The requirements are resolved lazily with `make` on the factory's owner.
    /// The graph records the generic key types used by those lookups.
    public func register<
        K: StorageKey, First: FactoryRequirementKey, each Rest: FactoryRequirementKey
    >(
        _ key: K.Type,
        lifetime: ServiceLifetime = .singleton,
        requires first: First.Type, _ rest: repeat (each Rest).Type,
        onShutdown: (@Sendable (K.Value) -> Void)? = nil,
        build: @escaping @Sendable (First.Value, repeat (each Rest).Value) -> K.Value
    ) {
        var requiredKeys: [any StorageKey.Type] = [First.self]
        for key in repeat (each Rest).self {
            requiredKeys.append(key)
        }
        register(key, lifetime: lifetime, requires: requiredKeys, onShutdown: onShutdown) { owner in
            build(owner.make(first), repeat owner.make(each rest))
        }
    }

    func containsLocalRegistration<K: StorageKey>(_ key: K.Type) -> Bool {
        storage.contains(FactoryKey<K>.self)
    }

    /// Resolves a service if one is registered here or on a parent, running its
    /// factory (and caching it, if a singleton). Returns `nil` otherwise.
    ///
    /// Resolution walks up to `parent` when the key is not registered locally,
    /// so a request resolves application-level singletons transparently.
    ///
    /// Singleton factories run under root `DependencyValues` (no overrides, this
    /// container bound) so a caller's overrides are never captured in a cached
    /// instance; transient factories see the caller's values.
    ///
    /// - Note: Factories run outside storage and cell locks. A singleton is
    ///   built once even under concurrent first use; competing callers wait for
    ///   publication. Recursive synchronous resolution and cycles spanning
    ///   concurrent cached-cell builds trap instead of waiting indefinitely.
    ///   External synchronization (for example, waiting on unrelated work from
    ///   inside factories) is not part of cycle detection.
    public func resolveIfRegistered<K: StorageKey>(_ key: K.Type) -> K.Value? {
        if let registration = storage.get(FactoryKey<K>.self) {
            let factory = registration.factory
            switch factory.lifetime {
            case .transient:
                return build(key, factory, values: DependencyValues.current)
            case .singleton:
                return registration.cell.value(keyName: String(describing: K.self)) {
                    var root = DependencyValues()
                    root.container = self
                    return build(key, factory, values: root)
                }
            }
        }
        return parent?.resolveIfRegistered(key)
    }

    /// Runs `factory` with `values` bound.
    private func build<K: StorageKey>(
        _ key: K.Type,
        _ factory: Factory<K.Value>,
        values: DependencyValues
    ) -> K.Value {
        let id = ResolutionID(container: ObjectIdentifier(self), key: ObjectIdentifier(key))
        return ResolutionStack.withResolution(id, keyName: String(describing: K.self)) {
            DependencyValues.$current.withValue(values) {
                factory.build(self)
            }
        }
    }

    /// Resolves a service, throwing ``CascadeKitError/serviceNotRegistered(_:)``
    /// when nothing is registered here or on any parent.
    public func resolve<K: StorageKey>(_ key: K.Type) throws -> K.Value {
        guard let value = resolveIfRegistered(key) else {
            throw CascadeKitError.serviceNotRegistered(String(describing: K.self))
        }

        return value
    }

    /// Resolves a service, trapping when nothing is registered. Use ``resolve(_:)``
    /// to handle the failure instead.
    public func make<K: StorageKey>(_ key: K.Type) -> K.Value {
        do {
            return try resolve(key)
        } catch {
            fatalError("No factory registered for \(K.self).")
        }
    }
}

/// Process-scoped container: singletons live for the lifetime of the app.
public final class AppScope: Container {
    public let storage = ServiceStorage()
    public let parent: (any Container)? = nil
    public init() {}

    /// Explicit teardown after all resolution and service use has ended.
    /// Hook order is unspecified; the container can be registered again.
    public func shutdown() {
        storage.shutdownAll()
    }
}

/// Request-scoped container: layers per-request state over the application,
/// falling through to it for anything not registered locally.
public final class RequestScope: Container {
    public let storage = ServiceStorage()
    public let parent: (any Container)?
    public init(application: AppScope) {
        self.parent = application
    }

    /// Drains request-owned services without shutting down the application.
    /// Stop resolution and use of affected services before shutdown. Hook order
    /// is unspecified; the request container can be registered again.
    public func shutdown() {
        storage.shutdownAll()
    }
}
