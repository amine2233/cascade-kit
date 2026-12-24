# CascadeKit

Dependency injection for Swift with two setup styles that work together: implicit task-local `@Dependency` and an explicit scoped `Container`. No dependencies. Swift 6, iOS 18 / macOS 15.

## Features

- `DependencyKey`, `DependencyValues`, `@Dependency`: implicit, task-local injection with `live`, `preview` and `test` contexts.
- `AppScope`, `RequestScope`, `register` / `make` / `resolve`: explicit scoped container with singleton and transient lifetimes and shutdown hooks.
- Bind a container with `withDependencies { $0.container = app }` and `@Dependency` returns its registrations.
- `withDependencies` and `withTestDependencies` for scoped overrides.
- New in unreleased 3.0.0: `DependencyScope` captures bindings for later execution, including isolated preview/test caches.
- New in unreleased 3.0.0: Inspect factory registration metadata and captured or derived dependency bindings without resolving services. See the [visitor metadata example](skills/cascade-kit/references/examples/ContainerVisitor/README.md).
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

## Isolated app tests (v3, unreleased)

`CascadeTestingKit` is an opt-in product for test targets in v3. To try it,
replace the v2 package dependency from [Install](#install) with a local v3
checkout that contains the product:

```swift
dependencies: [
    .package(path: "../cascade-kit"),
],
```

Add the product to the test target's dependencies alongside the app feature
module. If the tests import `CascadeKit` directly, list that product too:

```swift
.testTarget(
    name: "MyFeatureTests",
    dependencies: [
        "MyFeature",
        .product(name: "CascadeKit", package: "cascade-kit"),
        .product(name: "CascadeTestingKit", package: "cascade-kit"),
    ]
)
```

`CascadeTesting.withScope` runs synchronous or async code with fresh test
fallback caches on each call. The async form runs on the caller's actor, and
both forms restore the caller's bindings on return or throw. Explicit overrides
carry over unless replaced, including the identity of reference values. Pass
`container: app` or `container: request` to bind a container explicitly. An
override takes precedence over a request registration, which shadows the app
registration. Container singletons keep their existing ownership and lifetime;
the caller is responsible for shutting down any supplied containers.

Use the checks to verify different parts of the setup before running a feature:

- `checkRegistrations(_:in:)` checks factory visibility from a container via
  the metadata visitor. A found requirement includes the nearest owner's
  identity, type and depth. The check inspects storage and the parent chain;
  it does not call custom `Container.resolveIfRegistered` implementations or
  consider overrides and fallback defaults.
- `checkOverrides(_:in:)` checks explicit bindings in the current or supplied
  dependency scope. An inherited override or an override set to `nil` counts;
  a registration or a default value does not.
- `declaredDependencyGraph().validate()` checks the core graph's declarations
  from each factory's owner. `unknownRequirements` means the factory omitted
  its requirements (`requires: []` declares a known leaf).
  `missingRegistration` means a declared key has no factory in that owner's
  lookup chain.

The checks do not run factories, evaluate fallback defaults, or call shutdown
hooks. They cannot verify arbitrary dynamic dependencies. Use a feature test
to check actual behavior with your substituted service.

```swift
let registrations = CascadeTesting.checkRegistrations([InventoryServiceKey.self], in: app)
let graphDiagnostics = app.declaredDependencyGraph().validate().diagnostics
#expect(graphDiagnostics.isEmpty)

let result = try await CascadeTesting.withScope(container: app, overrides: {
    $0.inventoryService = InventoryServiceMock(items: stock)
}) {
    let overrides = CascadeTesting.checkOverrides([InventoryServiceKey.self])
    let diagnostics = registrations.diagnostics + overrides.diagnostics
    try #require(diagnostics.isEmpty, "\(diagnostics.joined(separator: "\n"))")
    return try await InventoryFeature().reorderList()
}
#expect(result == ["Folders", "Markers"])
```

See the runnable [inventory feature tests](Tests/CascadeTestingKitTests/InventoryFeatureTests.swift)
for the complete setup and a missing-registration example:
`swift test --filter InventoryFeatureTests`.

## Documentation

The DocC catalog is in `Sources/CascadeKit/Documentation.docc`: a getting started article, a complete guide, architecture documentation, both migration guides and examples. Build it with `mise run build_documentations`.

## Skill and examples

[CascadeKit agent skill](skills/cascade-kit/SKILL.md) teaches dependency injection, test and preview overrides, app and request lifetimes, and v3 captured scopes. It includes focused Swift examples and four standalone packages targeting the v2 release:

- `CLI`: swift-argument-parser command-line tool.
- `VaporServer`: Vapor server with a request scope per request.
- `HummingbirdTodo`: Hummingbird 2 server.
- `MCP`: stdio MCP server built on the Swift MCP SDK.

The [visitor metadata example](skills/cascade-kit/references/examples/ContainerVisitor/README.md) runs against the local v3 checkout and includes a [declared dependency startup check](skills/cascade-kit/references/examples/ContainerVisitor/README.md#declared-dependency-startup-check).
The standalone [SwiftGraph validation example](skills/cascade-kit/references/examples/SwiftGraphValidation/README.md) compares both validators on the same declared dependency snapshot.

Install the skill into a project for Claude Code, Codex, and Gemini CLI with [skills.sh](https://skills.sh).

```bash
npx skills add amine2233/cascade-kit --skill cascade-kit -a claude-code -a codex -a gemini-cli
```

To install the skill from a local checkout, run `npx skills add /path/to/cascade-kit --skill cascade-kit -a claude-code -a codex -a gemini-cli` from the destination project.

### Use in Codex and Gemini CLI

Both agents discover the project skill at `.agents/skills/cascade-kit/SKILL.md` after installation. Start the agent from the destination project.

- **Codex** — Type `$cascade-kit Add a testable API client to this Swift package` in the prompt. You can also select the skill from `/skills`. [Codex skill invocation](https://developers.openai.com/blog/eval-skills)
- **Gemini CLI** — Run `/skills list` to confirm that `cascade-kit` appears. Use `/skills reload` if you installed it during the session. Ask “Use the cascade-kit skill to add a testable API client to this Swift package” and approve activation if prompted. [Gemini CLI skills](https://geminicli.com/docs/cli/skills/)

### Claude Code plugin

You can also install it as a Claude Code plugin.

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
