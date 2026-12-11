# SwiftUI apps and libraries

## Configure a SwiftUI preview

A SwiftUI action such as `.task` runs after the view is constructed. Set the binding around the action itself. This example uses `GreetingClient` from the [core examples](core-examples.md) with its declarations placed in the app target.

```swift
import CascadeKit
import Observation
import SwiftUI

@MainActor
@Observable
final class GreetingModel {
    @ObservationIgnored @Dependency(\.greeting) private var client
    private(set) var title = ""

    func load() {
        title = client.greeting("Ada")
    }
}

struct GreetingView: View {
    @State private var model = GreetingModel()
    var previewClient: GreetingClient? = nil

    var body: some View {
        Text(model.title)
            .task {
                withDependencies {
                    if let previewClient {
                        $0.context = .preview
                        $0.greeting = previewClient
                    }
                } operation: {
                    model.load()
                }
            }
    }
}

#Preview {
    GreetingView(previewClient: GreetingClient { "Preview, \($0)" })
}
```

For app-owned services, create the `AppScope` at the composition root and bind it around the work that uses it. From v3, a view can receive a `DependencyScope` and use `scope.run { model.load() }` inside its action. See [captured scopes](captured-scopes.md).

## Expose a library dependency

- Put the key and its accessor in the target that owns the service contract. Make both public when consumers in other targets need to override it.
- Keep host-specific registration at the app's composition root. The host can provide an explicit override or register the same key on a bound container.
- Use the library's existing initializer-based injection when the dependency is already passed explicitly. Add CascadeKit where scoped substitution is needed.
