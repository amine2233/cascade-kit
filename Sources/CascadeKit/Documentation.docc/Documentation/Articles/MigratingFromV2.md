# Migrating from v2 to v3

The next major version after 2.0.0 is 3.0.0 (unreleased). Minimum platforms and existing public APIs are unchanged.

## Delayed execution

Before, callers restored the raw task-local binding:

```swift
let values = DependencyValues.current
Task.detached {
    await DependencyValues.$current.withValue(values) { await effect() }
}
```

After:

```swift
let scope = DependencyScope.capture()
Task.detached {
    await scope.run { await effect() }
}
```

The old API remains available for compatibility. Ordinary withDependencies remains dynamic; @Dependency still resolves on access. Store the scope in an execution adapter, not in every dependency property wrapper.

## Preview isolation

Before, setting context to preview used a process-wide cache.

```swift
withDependencies { $0.context = .preview } operation: { makeFeature() }
```

This behavior remains unchanged. To get fresh default cells and clear an inherited container, opt in:

```swift
let scope = DependencyScope.isolatedPreview { $0.apiClient = .mock }
let feature = scope.run { makeFeature() }
// Later: scope.run { ... }
```

Use isolatedTest for a retained test snapshot; withTestDependencies keeps its existing semantics.

## Optional dependency overrides (bug fix)

In v2 an absent override for an optional-valued dependency could be incorrectly interpreted as a successful `nil` lookup and mask its registration or context default. In v3, the normal precedence applies: an absent override falls through to the registration, then the default; explicitly assigning `nil` is still a valid override. If you relied on the accidental `nil` result, explicitly assign `nil` in the intended scope.

## Re-registration (behavior change)

Previously replacing a factory for an already initialized singleton left its old cached value in storage. In v3 replacing a registration retires that singleton, runs its hook, and the next resolution uses the new factory. If you relied on retaining the old singleton, do not register that key again. To switch implementations, stop all users first, then register again and resolve the new value. Transient replacement is unchanged.

The same calls now have different behavior:

```swift
let app = AppScope()
app.register(PoolKey.self) { _ in makeOldPool() }
let oldPool = app.make(PoolKey.self)
// Stop all users and resolution before replacing the registration.
app.register(PoolKey.self) { _ in makeNewPool() }
let pool = app.make(PoolKey.self)
// v2: returned oldPool; v3: returns the replacement pool.
```

Do not continue using oldPool after its registration is replaced. Shutdown remains explicit, with unspecified hook order. Stop all work before replacing registrations or shutting down; concurrent retirement and use are not supported. RequestScope now offers shutdown() for its own services. For example, after a request handler has completed, call `request.shutdown()`; shut down the application separately when all requests have completed.

Recursive uncached test defaults and cross-thread cell cycles now fail fast rather than overflowing or deadlocking. Break the cycle by introducing an acyclic dependency graph; no fallback or partial service is supplied.
