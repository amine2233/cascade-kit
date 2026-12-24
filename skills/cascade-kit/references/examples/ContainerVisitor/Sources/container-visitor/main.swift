import CascadeKit

enum DatabaseKey: StorageKey { typealias Value = String }
enum RequestIDKey: StorageKey { typealias Value = String }
enum TraceEnabledKey: DependencyKey { static let liveValue = false }
enum TraceLabelKey: DependencyKey { static let liveValue: String? = nil }

let app = AppScope()
app.register(DatabaseKey.self, onShutdown: { _ in }) { _ in "main" }

let request = RequestScope(application: app)
request.register(RequestIDKey.self, lifetime: .transient) { _ in "request-42" }

var validation = RequiredKeysVisitor(requiring: [DatabaseKey.self, RequestIDKey.self])
request.accept(&validation)
precondition(
    validation.missingKeys.isEmpty,
    "Missing service registrations: \(validation.missingKeys.map { String(reflecting: $0) })"
)

print(request.inspectionDescription)

let captured = withDependencies {
    $0.container = request
    $0[TraceEnabledKey.self] = true
} operation: {
    DependencyScope.current
}
let derived = captured.derived {
    $0.context = .test
    $0.container = app
    $0[TraceLabelKey.self] = nil
}

print("\nCaptured bindings:")
print(captured.inspectionDescription)
print("\nDerived bindings:")
print(derived.inspectionDescription)
