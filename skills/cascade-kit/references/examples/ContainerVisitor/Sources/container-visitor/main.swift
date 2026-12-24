import CascadeKit

enum DatabaseKey: StorageKey { typealias Value = String }
enum RequestIDKey: StorageKey { typealias Value = String }

let app = AppScope()
app.register(DatabaseKey.self) { _ in "main" }

let request = RequestScope(application: app)
request.register(RequestIDKey.self, lifetime: .transient) { _ in "request-42" }

var validation = RequiredKeysVisitor(requiring: [DatabaseKey.self, RequestIDKey.self])
request.accept(&validation)
precondition(
    validation.missingKeys.isEmpty,
    "Missing service registrations: \(validation.missingKeys.map { String(reflecting: $0) })"
)

var visitor = ContainerDescriptionVisitor()
request.accept(&visitor)
print(visitor.description)
