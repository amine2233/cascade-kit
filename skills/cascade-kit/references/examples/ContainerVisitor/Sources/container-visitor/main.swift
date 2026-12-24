import CascadeKit

enum DatabaseKey: StorageKey { typealias Value = String }
enum RequestIDKey: StorageKey { typealias Value = String }
enum TraceEnabledKey: DependencyKey { static let liveValue = false }
enum TraceLabelKey: DependencyKey { static let liveValue: String? = nil }

let app = AppScope()
app.register(DatabaseKey.self, requires: [], onShutdown: { _ in }) { _ in "main" }

let request = RequestScope(application: app)
request.register(RequestIDKey.self, lifetime: .transient, requires: DatabaseKey.self) { database in
    "\(database)/request-42"
}

let validation = request.declaredDependencyGraph().validate()
precondition(
    validation.diagnostics.isEmpty && validation.dependencyFirstOrder != nil,
    "Invalid declared dependency graph: \(validation.diagnostics)"
)

if CommandLine.arguments.dropFirst() == ["--startup-check"] {
    print("Declared dependency graph is valid.")
    print("Resolved request: \(request.make(RequestIDKey.self))")
    request.shutdown()
    app.shutdown()
} else {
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

    let report = InspectionReport(container: request, captured: captured, derived: derived)
    if CommandLine.arguments.dropFirst() == ["--json"] {
        print(try report.json())
    } else {
        print(report.text)
    }
}
