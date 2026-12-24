# Complete Guide

Every feature of CascadeKit and the rules that decide which value you get.

## Keys

``StorageKey`` binds a key type to a value type. Key types are never instantiated.

```swift
enum PoolKey: StorageKey { typealias Value = ConnectionPool }
```

``DependencyKey`` refines ``StorageKey`` and adds the defaults for each ``DependencyContext``. The same key works in both setup styles.

```swift
enum PoolKey: DependencyKey {
    static let liveValue = ConnectionPool(url: productionURL)
    static var testValue: ConnectionPool { ConnectionPool(url: inMemoryURL) }
}
```

| Context | Value used | When |
| --- | --- | --- |
| `.live` | `liveValue` | Default |
| `.preview` | `previewValue` | SwiftUI previews, defaults to `liveValue` |
| `.test` | `testValue` | Inside `withTestDependencies`, defaults to `liveValue` |

## Reading a dependency

```swift
struct Handler {
    @Dependency(\.pool) var pool
}
```

``Dependency`` reads ``DependencyValues/current``, a task-local, every time it is accessed.

## Which value do you get

For each read, in order:

1. An explicit override set with `withDependencies` or `withTestDependencies`.
2. A registration on the bound `container`, if one is bound.
3. The context default: `liveValue`, `previewValue` or `testValue`.

Inside `withTestDependencies`, an inherited container is cleared unless you bind it again, so a test that forgets an override reaches `testValue` instead of a real registration.

```swift
await withTestDependencies {
    $0.container = app
} operation: {
    // registrations on app now win over testValue
}
```

## Default value lifetimes

- By default, `liveValue` and `previewValue` are built once per process, even under concurrent first use; isolated scopes instead use their own fresh default cache.
- `testValue` is built once per `withTestDependencies` scope. Two reads in one scope return the same instance, so a stateful stub keeps its state. A new scope gets a new instance, and a nested `withDependencies` shares its parent's cache.
- Bare `.test` without a test or isolated scope stays uncached. Recursive defaults and cycles between cached factories trap instead of overflowing the stack or deadlocking.

## Scoped overrides

```swift
withDependencies {
    $0.clock = TestClock()
} operation: {
    // code here sees the test clock
}
```

The binding ends when the operation returns or throws. The async overloads take an `isolation:` parameter and run the operation on the caller's actor, so a `@MainActor` caller can use main-actor state inside it.

### Where overrides propagate

| API | Overrides propagate? |
| --- | --- |
| `async let`, child task, `TaskGroup` | Yes |
| `Task { … }` | Yes |
| `Task.detached { … }` | No |
| `DispatchQueue.async`, callbacks | No |

Where they do not, capture the values and bind them again:

```swift
let scope = DependencyScope.capture()
Task.detached {
    await scope.run { await effect() }
}
```

For retained isolated defaults use `DependencyScope.isolatedPreview()` or `DependencyScope.isolatedTest()`. See <doc:Architecture> for cache ownership and derivation.

For app tests, the opt-in `CascadeTestingKit` product adds synchronous and
asynchronous isolated execution helpers and checks for visible factory registrations
and explicit overrides. See [Isolated app tests](https://github.com/amine2233/cascade-kit#isolated-app-tests-v3-unreleased)
for the SwiftPM dependency and a runnable Swift Testing example.

## Containers

A ``Container`` owns a ``ServiceStorage`` and may fall back to a parent. ``AppScope`` lives for the process; ``RequestScope`` layers per-request state over an application.

```swift
let app = AppScope()
app.register(DatabaseKey.self, onShutdown: { $0.close() }) { _ in Database(url: url) }
app.register(UserRepositoryKey.self, lifetime: .transient) { container in
    UserRepositoryPostgres(database: container.make(DatabaseKey.self))
}

let request = RequestScope(application: app)
let repository = request.make(UserRepositoryKey.self)
```

### Lifetimes

``ServiceLifetime`` is `.singleton` (the default) or `.transient`.

- A singleton is built once on first use and cached on the container that registered it. Concurrent first callers wait for the one build.
- A transient service is built on every resolution and has no shutdown.
- A singleton factory runs under root `DependencyValues`: no overrides, with its own container bound. A caller's override is never captured in a cached instance. A transient factory sees its caller's values.

Lazy initialization runs factories synchronously outside storage and cell locks. Recursive dependency lookups (including uncached test defaults) and cycles spanning concurrent cached builds trap instead of deadlocking; arbitrary external waits are outside cycle detection.

Re-registering an initialized singleton retires it and runs its shutdown hook exactly once, so the next lookup uses the replacement. Stop resolution and service use before re-registering or shutting down. Hooks run outside locks in unspecified order; request shutdown only drains request-owned services, leaving the application untouched.

### Resolving

| Method | When nothing is registered |
| --- | --- |
| `make(_:)` | Traps with `No factory registered for <Key>.` |
| `resolve(_:)` | Throws ``CascadeKitError/serviceNotRegistered(_:)`` |
| `resolveIfRegistered(_:)` | Returns `nil` |

A factory that resolves its own key traps with `Recursive resolution of <Key>`.

### Validating declared dependencies at startup

Use `requires: []` for a factory with no direct requirements. A closure
registration can declare an array of key metatypes and perform its own lookups.
If you omit `requires`, inspection reports the requirements as unknown. Use
the typed overload to pass required key metatypes directly and receive their
values in the same order when the factory runs:

```swift
let app = AppScope()
app.register(DatabaseKey.self, requires: []) { _ in Database(url: url) }
app.register(UserRepositoryKey.self, requires: DatabaseKey.self) { database in
    UserRepositoryPostgres(database: database)
}

let graph = app.declaredDependencyGraph()
let validation = graph.validate()
precondition(validation.diagnostics.isEmpty && validation.dependencyFirstOrder != nil)
let repository = app.make(UserRepositoryKey.self)
```

Configure registrations and parent links before taking the snapshot, and
keep them stable during inspection. The graph captures local factory
registrations from the starting container and each distinct ancestor.
Nodes use owner and key metatype identities, so a shadowed parent factory
remains a separate node. Each edge runs from the dependent factory to the
nearest matching registration starting at that factory's owner. An ancestor
factory cannot look down into a child to satisfy a declared requirement.

Validation reports missing registrations, unknown requirements, self-loops,
declared dependency cycles, and cycles in the parent chain. The
`dependencyFirstOrder` covers known edges, with each dependency before its
dependents. It is absent for a declared dependency cycle; missing or unknown
requirements can still make an otherwise ordered graph incomplete. The
`mermaid()` and `graphvizDOT()` exports render the same registered nodes and
known edges with stable rendering-local IDs for equivalent snapshots in the
same build. Use the validation diagnostics to see which requirements are
missing or unknown.

Inspection, validation, and export run no factories, fallback defaults,
custom resolvers, or shutdown hooks. The model describes direct, owner-relative
container lookups. A singleton's ambient read uses fresh bindings at its
owner; an inherited transient's ambient read can see a caller-bound child
container or an explicit override. A direct lookup still starts at the owner
for either lifetime. Undeclared or conditional lookups, fallback defaults,
overrides, and custom resolvers can change what happens at runtime. A declared
cycle is evidence about declarations; a clean report does not guarantee
resolution will succeed. Runtime cycle checks and teardown behavior still
apply.

### Shutdown

`register(_:lifetime:onShutdown:_:)` takes a hook that runs once for each singleton that was built when `shutdown()` is called. Hooks run outside storage and cell locks. Replacing a registration retires its previously built singleton and invokes its hook once; the next lookup uses the new registration. Unbuilt registrations and transient values do not receive singleton hooks. Hook order is unspecified; arrange any dependent teardown explicitly. Stop all use and resolution before replacing registrations or shutting down.

```swift
request.shutdown() // request-owned services only
app.shutdown()     // after all requests and service use have ended
```

## Using both styles together

Bind a container to make registrations injectable:

```swift
let app = AppScope()
app.register(DatabaseKey.self) { _ in Database(url: url) }

await withDependencies {
    $0.container = app
} operation: {
    @Dependency(\.database) var database
    // database is the registered singleton
}
```

Bind a `RequestScope` per request so handlers see request-scoped registrations and the application's singletons through `@Dependency`.

## ServiceStorage

A thread-safe, type-keyed bag for values that need shutdown hooks. `Container` is built on it.

```swift
let storage = ServiceStorage()
storage.set(PoolKey.self, to: pool, onShutdown: { $0.close() })
let pool = storage.get(PoolKey.self)
storage.removeValue(for: PoolKey.self)
storage.shutdownAll()
```

`set` and `removeValue` run the shutdown hook of the value they replace or remove.

## Errors

``CascadeKitError`` is the module's only error type.

```swift
do {
    let database = try app.resolve(DatabaseKey.self)
} catch CascadeKitError.serviceNotRegistered(let name) {
    logger.error("Missing service \(name)")
}
```
