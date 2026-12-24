# Examples

Four runnable packages show CascadeKit in a command-line tool, two web servers and an MCP server. A fifth shows how to inspect a container hierarchy using the local v3 checkout.

## Overview

Each example is in `skills/cascade-kit/references/examples/` with its own `Package.swift`. The CLI, web server, and MCP examples use the published package and follow the same setup:

1. Declare services as `DependencyKey` values and expose them on `DependencyValues`.
2. Build an `AppScope` at the composition root and register the services that need a lifetime or a shutdown hook.
3. Bind the container with `withDependencies { $0.container = … }` around the work.
4. Read services with `@Dependency` and test them with `withTestDependencies`.

Run an example from its directory with `swift run`. The four integration examples also have tests you can run with `swift test`.

## Command-line tool

`references/examples/CLI` uses swift-argument-parser. The logic lives in a library target so it can be tested without parsing arguments.

```swift
public struct Actions: Sendable {
    @Dependency(\.greeter) private var greeter
    @Dependency(\.statusService) private var statusService
}

public func runInApp<R>(_ body: () async throws -> R) async rethrows -> R {
    let app = AppScope()
    app.register(StatusServiceKey.self, onShutdown: { $0.close() }) { _ in StatusServiceLive() }
    defer { app.shutdown() }
    return try await withDependencies({ $0.container = app }, operation: body)
}

struct Greet: AsyncParsableCommand {
    @Argument var name: String

    func run() async throws {
        print(try await runInApp { try Actions().greet(name: name) })
    }
}
```

`defer { app.shutdown() }` guarantees the shutdown hooks run when the command ends or throws.

## Vapor

`references/examples/VaporServer` shows why the container types are named `AppScope` and `RequestScope`: Vapor already owns `Application` and `Request`. A middleware creates a request scope for each request and binds it, so handlers read `@Dependency` without touching the request.

```swift
struct RequestScopeMiddleware: AsyncMiddleware {
    let appScope: AppScope

    func respond(to request: Vapor.Request, chainingTo next: any AsyncResponder) async throws -> Vapor.Response {
        let requestScope = RequestScope(application: appScope)
        return try await withDependencies {
            $0.container = requestScope
        } operation: {
            try await next.respond(to: request)
        }
    }
}

struct AppScopeShutdown: LifecycleHandler {
    let appScope: AppScope

    func shutdown(_ application: Vapor.Application) {
        appScope.shutdown()
    }
}
```

The application's singletons are visible through the request scope, and anything registered on the request scope stays private to that request. A Vapor test overrides the repository with `withTestDependencies`.

## Hummingbird

`references/examples/HummingbirdTodo` uses the same middleware idea with Hummingbird 2's `RouterMiddleware`.

```swift
struct RequestScopeMiddleware<Context: RequestContext>: RouterMiddleware {
    let appScope: AppScope

    func handle(
        _ request: Request,
        context: Context,
        next: (Request, Context) async throws -> Response
    ) async throws -> Response {
        let requestScope = RequestScope(application: appScope)
        return try await withDependencies {
            $0.container = requestScope
        } operation: {
            try await next(request, context)
        }
    }
}
```

The entry point shuts the scope down once the server stops:

```swift
let appScope = makeAppScope()
let app = buildApplication(appScope: appScope)
do {
    try await app.runService()
} catch {
    appScope.shutdown()
    throw error
}
appScope.shutdown()
```

## MCP server

`references/examples/MCP` is a stdio server built on the Swift MCP SDK with two tools, `add_note` and `list_notes`. The tool logic reads its store with `@Dependency`, so a test swaps in an in-memory store.

```swift
public struct NoteTools: Sendable {
    @Dependency(\.noteStore) private var store

    public func addNote(text: String) async throws -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw NotesError.emptyText }
        return "Added note #\(await store.add(trimmed))"
    }
}
```

The composition root registers the store with a shutdown hook and binds the container around the server run:

```swift
let app = AppScope()
app.register(NoteStoreKey.self, onShutdown: { _ in … }) { _ in NoteStoreInMemory() }

try await withDependencies { $0.container = app } operation: {
    try await run()
}
app.shutdown()
```

## Inspect a container hierarchy (v3)

Use `ContainerDescriptionVisitor` to see where services are registered without
running their factories. Starting from a request visits that scope first, then
its application. Each line lists the keys stored locally in that scope.

```swift
var visitor = ContainerDescriptionVisitor()
request.accept(&visitor)
print(visitor.description)
```

Use `RequiredKeysVisitor` at the composition root to check whether known service
keys have factories registered in the current scope or an ancestor. For example:

```swift
var validation = RequiredKeysVisitor(requiring: [DatabaseKey.self, RequestIDKey.self])
request.accept(&validation)
```

Inspect `validation.missingKeys` before starting work. This checks factory
registration by key type; it does not check task-local overrides or context defaults.

### Inspect registration metadata and scope bindings

Use `inspectionDescription` for a deterministic debug report. The container
report starts at the request (depth zero) and follows its parent chain in lookup
order. It lists each factory's original key type, service type, lifetime, and
whether a shutdown hook was supplied. To work with typed metadata instead of
text, pass a `ContainerMetadataVisitor` to `request.inspect(&visitor)`.

```swift
print(request.inspectionDescription)

let captured = withDependencies {
    $0.container = request
} operation: {
    DependencyScope.current
}
let derived = captured.derived {
    $0.container = app
    $0.context = .test
}
print(captured.inspectionDescription)
print(derived.inspectionDescription)
```

`scope.metadata` reports the stored context, effective default-cache policy,
bound container identity and type (if any), and the types of keys explicitly
overridden. Explicit overrides are assignments in `DependencyValues`, including
inherited overrides and optional `nil`. Container registrations and cached
defaults are not overrides. The default-cache policy can be process-wide, scoped
to `withTestDependencies`, isolated (even when a derived scope changes context),
or uncached for test defaults.

A registration is a factory added with `Container.register`, not a value
written directly to `ServiceStorage`. A shadowed key still appears in both
containers. Each container is snapshotted separately, so a walk is not a single
atomic view of a changing hierarchy. Inspection does not resolve services, run
defaults or shutdown hooks, or reveal stored values. Registration metadata
exposes explicitly declared requirements, but inspection cannot infer which
lookups a factory actually performs or what values those lookups would return,
including with custom resolution. It also cannot tell whether a default has
been cached or a configured hook will run.

The runnable `skills/cascade-kit/references/examples/ContainerVisitor` package
uses the local checkout.

## Notes

- Name an example package directory differently from its dependency. SwiftPM derives a package identity from the directory name, so a directory called `Vapor` or `Hummingbird` collides with the dependency of the same name. That is why these are `VaporServer` and `HummingbirdTodo`.
- Overrides do not cross `Task.detached` or dispatch queues. Servers that hand work to those must re-bind the values; see the propagation table in <doc:CompleteGuide>.
