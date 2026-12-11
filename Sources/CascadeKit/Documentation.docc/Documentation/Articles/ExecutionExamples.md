# Execution contexts in applications

ReduxKit is independent of CascadeKit. The following application-owned example uses the actual StoreExecutionContext, StoreService, Store.send, Store.binding and Store.run signatures in the neighboring ReduxKit working tree based on commit `3bcb7a4` (including its local, unreleased execution-hook changes). It requires a ReduxKit version that exposes those hooks. It is not a core dependency.

## Composition target

```swift
import CascadeKit
import ReduxKit
import SwiftUI

struct CascadeExecutionContext: StoreExecutionContext {
    let scope: DependencyScope

    init(scope: DependencyScope = .current) {
        self.scope = scope
    }

    @MainActor
    func execute(_ operation: @MainActor () -> Void) {
        scope.run { operation() }
    }

    @MainActor
    func executeAsync(_ operation: @MainActor () async -> Void) async {
        await scope.run { await operation() }
    }
}

struct APIClient: Sendable {
    let customers: @Sendable () async -> [String]
    let changes: @Sendable () -> [String]

    static let mockCustomers = Self(customers: { ["Ada"] }, changes: { ["Grace"] })
    static let empty = Self(customers: { [] }, changes: { [] })
}

enum APIClientKey: DependencyKey {
    static let liveValue = APIClient.empty // replace with production client
}

extension DependencyValues {
    var apiClient: APIClient {
        get { self[APIClientKey.self] }
        set { self[APIClientKey.self] = newValue }
    }
}

struct CustomerMiddleware: Middleware {
    @Dependency(\.apiClient) var apiClient
    func process(state: CustomerState, with action: CustomerAction) async -> CustomerAction? {
        guard action == .load else { return nil }
        return .received(await apiClient.customers())
    }
}

struct CustomerService: StoreService {
    @Dependency(\.apiClient) var apiClient
    func actions() -> AsyncStream<CustomerAction> {
        // Called later under Store.run's restored context.
        let customers = apiClient.changes()
        return AsyncStream { continuation in
            continuation.yield(.received(customers))
            continuation.finish()
        }
    }
}

@MainActor
func makeCustomerStore() -> Store<CustomerState, CustomerAction> {
    Store(
        initialState: CustomerState(),
        reducer: CustomerReducer(),
        middlewares: [CustomerMiddleware()],
        services: [CustomerService()],
        executionContext: CascadeExecutionContext()
    )
}

#Preview("Customers") {
    let scope = DependencyScope.isolatedPreview { $0.apiClient = .mockCustomers }
    let store = scope.run { makeCustomerStore() }
    CustomerView(store: store)
}

#Preview("Empty") {
    let scope = DependencyScope.isolatedPreview { $0.apiClient = .empty }
    let store = scope.run { makeCustomerStore() }
    CustomerView(store: store)
}
```

Both previews use independent default caches and overrides. The view is constructed outside the binding, but the store retains the adapter captured during creation. Existing dynamic creation also works: `withDependencies { $0.context = .preview; $0.apiClient = .mockCustomers } operation: { makeCustomerStore() }` (unoverridden preview defaults are process-wide in this variant).

## View/feature code

No CascadeKit import is required in this file. If splitting these types into a separate module, expose the appropriate public feature declarations to the composition target:

```swift
import SwiftUI
import ReduxKit

struct CustomerState: Hashable, Sendable {
    var customers: [String] = []
    var query = ""
}

enum CustomerAction: Actionable {
    case load
    case received([String])
    case query(String)
}

struct CustomerReducer: Reducer {
    func reduce(oldState: CustomerState, with action: CustomerAction) -> CustomerState {
        var state = oldState
        switch action {
        case .load: break
        case let .received(customers): state.customers = customers
        case let .query(query): state.query = query
        }
        return state
    }
}

struct CustomerView: View {
    let store: Store<CustomerState, CustomerAction>

    var body: some View {
        VStack {
            TextField("Search", text: store.binding(extract: { $0.query }, embed: CustomerAction.query))
            List(store.customers.filter { store.query.isEmpty || $0.contains(store.query) }, id: \.self) {
                Text($0)
            }
            Button("Reload") { Task { await store.send(.load) } }
        }
        .task { await store.run() }
    }
}
```

ReduxKit must invoke its execution hook for sends, binding updates and service runs. CascadeKit alone cannot make arbitrary delayed calls inherit an expired TaskLocal. Service tasks created by Store.run inherit its binding. External callbacks should capture the dependency value or explicitly run the scope; detached tasks never inherit it automatically. The finite stream here is a small example; a real service should handle stream termination, cleanup and cancellation.

## Other application patterns

- Standalone SwiftUI: retain a scope in a model or composition root; wrap each delayed effect with `await scope.run { await model.load() }`. Do not rely on view construction to persist a binding.
- CLI: construct a scope at entry, then `try await scope.run { try await command.execute() }`.
- Backend: create a request container, defer its shutdown, bind it with `DependencyScope.capture { $0.container = request }`, and await the complete request handler under run. Drain requests before app shutdown.
- Tests: use `withTestDependencies` for immediate work or `DependencyScope.isolatedTest { $0.apiClient = .empty }` for reusable delayed work. Each isolated scope owns fresh cache cells, not deep-cloned service references.
