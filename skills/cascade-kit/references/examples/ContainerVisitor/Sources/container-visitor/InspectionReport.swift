import CascadeKit
import Foundation

struct InspectionReport: Encodable {
    let containers: [ContainerReport]
    let captured: ScopeReport
    let derived: ScopeReport

    init(container: any Container, captured: DependencyScope, derived: DependencyScope) {
        var visitor = ReportVisitor()
        container.inspect(&visitor)
        containers = visitor.containers
        self.captured = ScopeReport(captured.metadata)
        self.derived = ScopeReport(derived.metadata)
    }

    var text: String {
        let sections =
            containers.map(\.text) + [
                "Captured bindings:\n\(captured.text)",
                "Derived bindings:\n\(derived.text)",
            ]
        return sections.joined(separator: "\n\n")
    }

    func json() throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return String(decoding: try encoder.encode(self), as: UTF8.self)
    }
}

private struct ReportVisitor: ContainerMetadataVisitor {
    var containers: [ContainerReport] = []

    mutating func visit(_ metadata: ContainerMetadata) {
        containers.append(ContainerReport(metadata))
    }
}

struct ContainerReport: Encodable, Sendable {
    let type: String
    let depth: Int
    let total: Int
    let singleton: Int
    let transient: Int
    let registrations: [RegistrationReport]

    init(_ metadata: ContainerMetadata) {
        type = presentationName(metadata.containerType)
        depth = metadata.depth
        total = metadata.registrations.count
        singleton = metadata.registrations.count { $0.lifetime == .singleton }
        transient = metadata.registrations.count { $0.lifetime == .transient }
        registrations = metadata.registrations.map(RegistrationReport.init).sorted {
            $0.sortKey < $1.sortKey
        }
    }

    var text: String {
        let heading =
            "\(type) (depth \(depth)): local registrations = \(total) (singleton: \(singleton), transient: \(transient))"
        let rows = registrations.isEmpty ? ["  <empty>"] : registrations.map(\.text)
        return ([heading] + rows).joined(separator: "\n")
    }
}

struct RegistrationReport: Encodable, Sendable {
    let key: String
    let service: String
    let lifetime: String
    let hasShutdownHook: Bool

    init(_ metadata: RegistrationMetadata) {
        key = presentationName(metadata.key)
        service = presentationName(metadata.serviceType)
        lifetime = String(describing: metadata.lifetime)
        hasShutdownHook = metadata.hasShutdownHook
    }

    fileprivate var sortKey: (String, String, String, Int) {
        (key, service, lifetime, hasShutdownHook ? 1 : 0)
    }

    var text: String {
        "  \(key) -> \(service) [\(lifetime), shutdown hook: \(hasShutdownHook ? "yes" : "no")]"
    }
}

struct ScopeReport: Encodable {
    let context: String
    let defaultCachePolicy: String
    let container: String?
    let explicitOverrides: [String]

    init(_ metadata: DependencyScopeMetadata) {
        context = String(describing: metadata.context)
        defaultCachePolicy = String(describing: metadata.defaultCachePolicy)
        container = metadata.containerType.map { presentationName($0) }
        explicitOverrides = metadata.explicitOverrideKeys.map { presentationName($0) }.sorted()
    }

    private enum CodingKeys: String, CodingKey {
        case context, defaultCachePolicy, container, explicitOverrides
    }

    func encode(to encoder: any Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(context, forKey: .context)
        try fields.encode(defaultCachePolicy, forKey: .defaultCachePolicy)
        try fields.encode(container, forKey: .container)
        try fields.encode(explicitOverrides, forKey: .explicitOverrides)
    }

    var text: String {
        let overrides =
            explicitOverrides.isEmpty ? "<empty>" : explicitOverrides.joined(separator: ", ")
        return """
        DependencyScope (context: \(context), default cache: \(defaultCachePolicy)):
          Container: \(container ?? "<unbound>")
          Explicit overrides: \(overrides)
        """
    }
}

private func presentationName(_ type: Any.Type) -> String {
    String(reflecting: type)
        .replacing(/\(unknown context at \$[0-9a-fA-F]+\)\./, with: "")
        .precomposedStringWithCanonicalMapping
}
