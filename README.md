# CascadeKit

Dependency injection for Swift with two setup styles that work together: implicit task-local `@Dependency` and an explicit scoped `Container`. No dependencies. Swift 6, iOS 18 / macOS 15.

## Features

- `DependencyKey`, `DependencyValues`, `@Dependency`: implicit, task-local injection with `live`, `preview` and `test` contexts.
- `AppScope`, `RequestScope`, `register` / `make` / `resolve`: explicit scoped container with singleton and transient lifetimes and shutdown hooks.
- Bind a container with `withDependencies { $0.container = app }` and `@Dependency` returns its registrations.
- `withDependencies` and `withTestDependencies` for scoped overrides.
- New in unreleased 3.0.0: `DependencyScope` captures bindings for later execution, including isolated preview/test caches.
- `ServiceStorage`: thread-safe, type-keyed storage with shutdown hooks.

## Install

```swift
dependencies: [
    .package(url: "https://github.com/amine2233/cascade-kit.git", from: "2.0.0"),
],
```

Then add `CascadeKit` to your target's dependencies.

## Quick start

```swift
struct APIClientKey: DependencyKey {
    static let liveValue: any APIClient = APIClientLive()
    static let testValue: any APIClient = APIClientStub()
}

extension DependencyValues {
    var apiClient: any APIClient {
        get { self[APIClientKey.self] }
        set { self[APIClientKey.self] = newValue }
    }
}

struct ItemsFeature {
    @Dependency(\.apiClient) var apiClient
}

await withTestDependencies {
    $0.apiClient = APIClientStub(items: [.sample])
} operation: {
    // ItemsFeature sees the stub
}
```

## Captured execution (v3, unreleased)

```swift
let scope = DependencyScope.isolatedPreview {
    $0.apiClient = APIClientStub(items: [.sample])
}
// Later, even after the creation binding ends:
await scope.run {
    await feature.load()
}
```

Scopes copy bindings, not reference values, and never own container shutdown.
See the [architecture](Sources/CascadeKit/Documentation.docc/Documentation/Articles/Architecture.md),
[v2 migration guide](Sources/CascadeKit/Documentation.docc/Documentation/Articles/MigratingFromV2.md)
and [ReduxKit integration](Sources/CascadeKit/Documentation.docc/Documentation/Articles/ExecutionExamples.md).

## Documentation

The DocC catalog is in `Sources/CascadeKit/Documentation.docc`: a getting started article, a complete guide, architecture documentation, both migration guides and examples. Build it with `mise run build_documentations`.

## Skill and examples

`skills/cascade-kit` is an agent skill that creates and extends projects with CascadeKit. Its `references/examples/` holds four runnable packages, each with its own `Package.swift` so the library stays dependency free:

- `CLI`: swift-argument-parser command-line tool.
- `VaporServer`: Vapor server with a request scope per request.
- `HummingbirdTodo`: Hummingbird 2 server.
- `MCP`: stdio MCP server built on the Swift MCP SDK.

Install the skill with [skills.sh](https://skills.sh):

```bash
npx skills add amine2233/cascade-kit
```

or as a Claude Code plugin:

```bash
/plugin marketplace add amine2233/cascade-kit
/plugin install cascade-kit@cascade-kit
```

## Migrating from v1

See the migration guide in the DocC catalog (`MigratingFromV1.md`).

## Development

```bash
swift build
swift test
```

`mise.toml` defines helper tasks: `mise run format`, `mise run test`, `mise run release --dry-run`.
