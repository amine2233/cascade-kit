# Scope and resolution architecture

CascadeKit 3 distinguishes four concepts:

- Dynamic scope: a task-local binding for the duration of an operation.
- Captured scope: an immutable, Sendable snapshot of bindings, reusable later.
- Container lifetime: ownership of registered services; independent of task-local bindings.
- Execution context: the application/framework hook responsible for restoring a captured scope when work actually runs.

## Resolution

```text
@Dependency (at access time)
        |
DependencyValues.current
        |
explicit override? -- yes --> value
        | no
container registration? -- yes --> singleton or transient (walk parents)
        | no
context default --> selected cache --> value
```

A direct container lookup does not consult explicit dependency overrides. Singleton factories run with root live values bound to their owning container; transient factories inherit caller values. A missing registration returns nil from resolveIfRegistered, throws from resolve, and traps from make. Implicit injection falls back to the selected default. Preview/test defaults still fall back to liveValue unless specialized; provide safe fixtures rather than relying on implicit strictness.

## Creating and restoring a scope

Use `DependencyScope.current` or `DependencyScope.capture()` to snapshot the current bindings. The explicit initializer `DependencyScope(values)` accepts a `DependencyValues` value; use `capture { ... }` to snapshot with local overrides or `derived { ... }` to create a child from a retained scope.

```swift
let base = DependencyScope.capture { $0.clock = TestClock() }
let child = base.derived { $0.apiClient = .mock }
let result = try child.run { try calculate() }
let response = try await child.run { try await load() }
```

Capturing the scope does not install it. Use `run` to temporarily install its bindings and restore the caller on success, throw or cancellation.

## Cache ownership

| Creation | Default cache | Container |
| --- | --- | --- |
| Fresh plain values / capture outside an isolated scope | Process-wide live and preview; bare test uncached | Explicit or inherited |
| withTestDependencies | New test cache; live and preview remain process-wide | Cleared unless rebound |
| isolatedPreview / isolatedTest | Fresh cache for every context, keyed by key and context | Cleared unless rebound |
| derived | Shares parent cache policy and cells | Inherited unless changed |

Explicit overrides are copied, including when creating isolated scopes. Reference-valued overrides, static defaults and containers are not deep copied. A factory that returns a static shared reference cannot be made independent by a fresh cache. Use computed defaults for independent instances; use overrides for dependencies whose configuration must vary. A shared cache's first resolution determines its value, even if a derived scope has different overrides. Avoid defaults that capture ambient configuration.

```text
dynamic binding: [ create scope ] ends
captured scope:       |-------------------- retained by owner -----------------|
cache:                |-------------------- shared with derived scopes --------|
caller:                                 [ scope.run ]        [ scope.run ]
container:    [ register ]----------------------------------------[ shutdown ]
```

Capturing does not initialize dependencies or transfer container ownership. Owners must end work and shut down containers explicitly. Request shutdown does not shut down its parent. Hooks run outside storage locks; hook order is unspecified, so coordinate dependent teardown explicitly. Register or replace services and shut down only after all resolution and use is quiescent.

## Concurrency

| Execution | Binding inherited? |
| --- | --- |
| Synchronous calls, awaited calls, actor hops | Yes |
| async let, task groups | Yes |
| Task {} created inside binding | Yes, at task creation |
| Task.detached | No; explicitly run the scope |
| Later calls after binding ends | No; explicitly run the scope |
| GCD callbacks | No guaranteed propagation; explicitly run the scope |

Both run overloads return generic results and rethrow errors. The async overload preserves caller isolation; cancellation is cooperative and the task-local binding is restored when the operation returns or throws. No new task is created by run.

Cache dictionary locks protect cell lookup only. Cell state locks protect publication, not factory execution. Contending synchronous callers wait for publication. Synchronous nested resolution is tracked by thread-local identities, and a shared cell wait graph detects dependency cycles spanning concurrent singleton/default builds. This tracking is distinct from the task-local dependency bindings and cannot leak into tasks inherited from a factory. Cycles trap rather than returning partial values or deadlocking. Factories should be synchronous, bounded, and must not enqueue work and synchronously wait for it; external blocking or custom container cycles are outside this graph. Cache hits avoid graph traversal; unresolved nested factories incur synchronization and graph search. No strict default policy, global configuration, new lifetime, or framework dependency is introduced.
