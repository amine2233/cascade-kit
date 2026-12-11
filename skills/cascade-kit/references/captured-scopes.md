# Captured scopes in v3

Use these examples with a package revision that exposes `DependencyScope`. They extend the same test target and declarations as [Core examples](core-examples.md).

## Capture a binding and derive a variant

`current` captures the active binding. A derived scope can change overrides and still share the parent's container and default caches.

```swift
@Test
func captureAndDerive() {
    let welcome = WelcomeScreen()
    let captured = withDependencies {
        $0.greeting = GreetingClient { "Preview, \($0)" }
    } operation: {
        DependencyScope.current
    }
    let variant = captured.derived {
        $0.greeting = GreetingClient { "Variant, \($0)" }
    }

    #expect(captured.run { welcome.title(for: "Ada") } == "Preview, Ada")
    #expect(variant.run { welcome.title(for: "Ada") } == "Variant, Ada")
    #expect(welcome.title(for: "Ada") == "Hello, Ada")
}
```

## Restore the binding inside a detached task

Capture at the boundary where configuration is known. Wrap the actual dependency reads with `run`. The async overload preserves the caller's actor.

```swift
@Test
func detachedWorkRestoresV3Scope() async {
    let scope = DependencyScope.capture {
        $0.greeting = GreetingClient { "Worker, \($0)" }
    }
    let result = await Task.detached {
        await scope.run {
            await Task.yield()
            return WelcomeScreen().title(for: "Ada")
        }
    }.value

    #expect(result == "Worker, Ada")
}
```

## Build independent preview defaults

Isolated scopes keep explicit overrides, clear the inherited container, and create fresh default caches. A derived scope shares those caches. Bind a container inside the isolation closure to opt in.

```swift
enum PreviewID: DependencyKey {
    static var liveValue: RequestID { RequestID() }
}

@Test
func previewCachesAreIndependent() {
    let first = DependencyScope.isolatedPreview()
    let second = DependencyScope.isolatedPreview()
    let id = first.run { DependencyValues.current[PreviewID.self] }

    #expect(first.derived { _ in }.run { DependencyValues.current[PreviewID.self] } === id)
    #expect(second.run { DependencyValues.current[PreviewID.self] } !== id)
}
```

Use `isolatedTest` when a test needs the same setup across several separate operations. Use `withTestDependencies` for one operation. Captures preserve reference identity, so keep shared objects safe to use concurrently. Keep the owning app or request scope alive until all captured work using it completes, then shut it down explicitly.

On v3, an explicitly overridden optional `nil` wins. A missing override falls through to the container or context default. Request scopes can shut down their own services, and singleton re-registration retires the previous instance and runs its shutdown hook. Stop dependent work and resolution before re-registration or teardown.
