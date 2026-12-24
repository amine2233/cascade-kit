---
name: cascade-kit
description: Use CascadeKit for dependency injection in Swift apps, libraries, CLIs, Vapor and Hummingbird servers, and MCP servers. Use when adding or debugging DependencyKey and @Dependency, substituting test or preview services, wiring AppScope or RequestScope, capturing DependencyScope, or migrating CascadeKit code.
---

# CascadeKit

Check the consuming project's package pin first. The released v2 examples use `https://github.com/amine2233/cascade-kit.git` with `from: "2.0.0"` and the `CascadeKit` product. `DependencyScope` and request-owned shutdown require the v3 implementation. Use the existing pin unless the task calls for changing it. CascadeKit requires Swift 6, iOS 18 or macOS 15.

## Choose a setup

- Start with a `DependencyKey`, a read/write accessor on `DependencyValues`, and `@Dependency` at the point of use. Use `withDependencies` for a temporary override and `withTestDependencies` for tests.
- Add an `AppScope` or `RequestScope` when you need lazy registration, singleton or transient lifetimes, or parent lookup. Bind the container around the work that reads `@Dependency`. A `DependencyKey` also conforms to `StorageKey`, so both APIs can use the same key.
- Capture the binding explicitly if work will run after the original operation returns or in a detached task. Use `DependencyScope` on v3 or capture and rebind `DependencyValues` on v2.

## Lookup and lifetime

- `@Dependency` resolves on each access. An explicit override wins, followed by a registration in the bound container or its parents, then the current context's default. Direct `container.resolve(Key.self)` uses registrations only and throws when missing. `make` traps when missing.
- `withTestDependencies` clears the inherited container and caches test defaults for the operation. Set a test default or override for services with side effects because `testValue` defaults to `liveValue`.
- Singleton factories run with root values bound to the owning container. Transient factories see the caller's dependency values. The scope that owns a singleton owns its shutdown hook. Keep dependent work within the scope's lifetime.
- Task-local values are inherited by child tasks and `Task { }`. Rebind explicitly in `Task.detached`, dispatch blocks, or callbacks that escape the binding.

## Examples and references

| Task                                                                           | Read                                                                                |
| ------------------------------------------------------------------------------ | ----------------------------------------------------------------------------------- |
| Add a service, write tests, or understand the two lookup paths                 | [Core examples](references/core-examples.md) and [API reference](references/api.md) |
| Capture, derive, and restore v3 bindings                                       | [Captured scope examples](references/captured-scopes.md)                            |
| Inject SwiftUI view models, configure previews, or expose a library dependency | [SwiftUI and libraries](references/swiftui-and-library.md)                          |
| Build an ArgumentParser CLI                                                    | [CLI package](references/examples/CLI/README.md)                                    |
| Bind dependencies per Vapor request                                            | [Vapor package](references/examples/VaporServer/README.md)                          |
| Bind dependencies around a Hummingbird router                                  | [Hummingbird package](references/examples/HummingbirdTodo/README.md)                |
| Build a stdio MCP server                                                       | [MCP package](references/examples/MCP/README.md)                                    |
| Inspect registrations along a scope chain (local v3 checkout)                  | [Container visitor example](references/examples/ContainerVisitor/README.md)         |
| Compare declared dependency cycle detection (local v3 checkout)                | [SwiftGraph validation example](references/examples/SwiftGraphValidation/README.md) |
| Update renamed v1 APIs                                                         | [v1 to v2 migration](references/migration-v1-to-v2.md)                              |

For an existing project, follow its key, accessor, and composition-root conventions. For a new project, use the relevant example's manifest, entry point, and tests. The four complete packages target released v2. Build and test using the consumer's Swift toolchain.
