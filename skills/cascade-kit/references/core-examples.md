# Core examples for v2 and v3

The blocks below can live together in a Swift Testing test target that depends on the `CascadeKit` product.

## Define and read a dependency

A closure client is enough for a service with one operation. Use a `Sendable` protocol when several related operations need to be substituted together.

```swift
import CascadeKit
import Testing

struct GreetingClient: Sendable {
    var greeting: @Sendable (String) -> String
}

enum GreetingKey: DependencyKey {
    static let liveValue = GreetingClient { "Hello, \($0)" }
    static let testValue = GreetingClient { "Test, \($0)" }
}

extension DependencyValues {
    var greeting: GreetingClient {
        get { self[GreetingKey.self] }
        set { self[GreetingKey.self] = newValue }
    }
}

struct WelcomeScreen {
    @Dependency(\.greeting) private var client

    func title(for name: String) -> String {
        client.greeting(name)
    }
}
```

## Override a consumer that already exists

```swift
@Test
func testOverrideIsScoped() {
    let welcome = WelcomeScreen()
    let title = withTestDependencies {
        $0.greeting = GreetingClient { "Welcome, \($0)!" }
    } operation: {
        welcome.title(for: "Ada")
    }

    #expect(title == "Welcome, Ada!")
    #expect(welcome.title(for: "Ada") == "Hello, Ada")
}
```

## Bind an app container and override one request

The request falls back to the app's registration. The nested task-local override affects the property wrapper. Direct resolution still returns the app registration.

```swift
@Test
func requestLookupAndTaskOverride() throws {
    let app = AppScope()
    defer { app.shutdown() }
    app.register(GreetingKey.self) { _ in GreetingClient { "Server, \($0)" } }
    let request = RequestScope(application: app)
    let welcome = WelcomeScreen()

    try withDependencies { $0.container = request } operation: {
        #expect(welcome.title(for: "Ada") == "Server, Ada")

        try withDependencies {
            $0.greeting = GreetingClient { "Request, \($0)" }
        } operation: {
            #expect(welcome.title(for: "Ada") == "Request, Ada")
            let registered = try request.resolve(GreetingKey.self)
            #expect(registered.greeting("Ada") == "Server, Ada")
        }

        withTestDependencies {
            #expect(welcome.title(for: "Ada") == "Test, Ada")
        }
    }
}
```

## Choose a service lifetime

Use a `StorageKey` for an explicitly resolved service that has no context defaults. Register singletons with the container that owns them and shut that container down after its consumers finish.

```swift
final class RequestID: Sendable {}

enum SharedID: StorageKey { typealias Value = RequestID }
enum FreshID: StorageKey { typealias Value = RequestID }

@Test
func requestInheritsSingletonAndBuildsTransients() throws {
    let app = AppScope()
    defer { app.shutdown() }
    app.register(SharedID.self) { _ in RequestID() }
    let request = RequestScope(application: app)
    request.register(FreshID.self, lifetime: .transient) { _ in RequestID() }

    let shared = try request.resolve(SharedID.self)
    #expect(shared === app.make(SharedID.self))
    #expect(request.make(FreshID.self) !== request.make(FreshID.self))
}
```

## Carry v2 bindings into detached work

```swift
@Test
func detachedWorkRestoresV2Binding() async {
    let values = withDependencies {
        $0.greeting = GreetingClient { "Background, \($0)" }
    } operation: {
        DependencyValues.current
    }

    let title = await Task.detached {
        DependencyValues.$current.withValue(values) {
            WelcomeScreen().title(for: "Ada")
        }
    }.value

    #expect(title == "Background, Ada")
}
```
