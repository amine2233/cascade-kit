/// An operation performed on the metadata snapshot of each visited container.
public protocol ContainerMetadataVisitor: Sendable {
    /// Visits one container's metadata. The visitor can accumulate state across calls.
    mutating func visit(_ metadata: ContainerMetadata)
}

/// A snapshot of one container and its local factory registrations.
public struct ContainerMetadata: Sendable {
    /// The container's process-local identity, for comparisons among live containers.
    public let identity: ObjectIdentifier
    /// The dynamic type of the container.
    public let containerType: any Container.Type
    /// Distance from the starting container, which has depth zero.
    public let depth: Int
    /// Factories registered in this container's storage, in unspecified order.
    public let registrations: [RegistrationMetadata]
}

/// The configuration supplied when registering a factory.
public struct RegistrationMetadata: Sendable {
    /// The original key metatype, erased to carry type identity without its `StorageKey` conformance.
    public let key: Any.Type
    /// The service type declared by the key, whether or not a service has been built.
    public let serviceType: any Sendable.Type
    /// The registered factory's lifetime.
    public let lifetime: ServiceLifetime
    /// Whether a shutdown hook was supplied, regardless of whether it will run.
    public let hasShutdownHook: Bool
    /// The required key metatypes, or `nil` if the factory did not declare them.
    /// An empty array indicates a known leaf. Like `key`, these are type identities.
    public let requiredKeys: [Any.Type]?
}

/// The effective cache policy for context defaults in a dependency scope.
public enum DefaultCachePolicy: Sendable, Equatable {
    /// Defaults use the process-wide cache for the live or preview context.
    case processWide
    /// Test defaults use the cache created by `withTestDependencies`.
    case scopedTest
    /// Defaults use an isolated scope's cache, even if its context changes.
    case isolated
    /// Test defaults are built on every default lookup.
    case uncachedTest
}

/// A dependency scope's bindings, without resolved or stored values.
public struct DependencyScopeMetadata: Sendable {
    /// The captured context for fallback defaults.
    public let context: DependencyContext
    /// The fallback cache policy, independent of any key's resolution or cache contents.
    public let defaultCachePolicy: DefaultCachePolicy
    /// The bound container's process-local identity, or `nil` if no container is bound.
    public let containerIdentity: ObjectIdentifier?
    /// The bound container's dynamic type, or `nil` if no container is bound.
    public let containerType: (any Container.Type)?
    /// Keys explicitly set in the scope, including to optional `nil`, in unspecified order.
    public let explicitOverrideKeys: [any DependencyKey.Type]
}

extension Container {
    /// A deterministic debug report of local registrations in lookup order.
    ///
    /// Work is proportional to the number of visited scopes plus the cost of
    /// sorting their local registrations by type name.
    public var inspectionDescription: String {
        var visitor = InspectionText()
        inspect(&visitor)
        return visitor.lines.joined(separator: "\n")
    }
}

extension DependencyScope {
    /// A deterministic debug report of the stored bindings.
    ///
    /// Access sorts the explicit override key names.
    public var inspectionDescription: String {
        InspectionText.describe(metadata)
    }
}

private struct InspectionText: ContainerMetadataVisitor {
    var lines: [String] = []

    mutating func visit(_ metadata: ContainerMetadata) {
        let container = inspectionTypeName(metadata.containerType)
        let registrations = metadata.registrations.map { registration in
            let key = inspectionTypeName(registration.key)
            let service = inspectionTypeName(registration.serviceType)
            let hook = registration.hasShutdownHook ? "yes" : "no"
            return (key, "\(service) [\(registration.lifetime), shutdown hook: \(hook)]")
        }.sorted(by: <)

        if registrations.isEmpty {
            lines.append("\(container) (depth \(metadata.depth)): <empty>")
        } else {
            lines.append("\(container) (depth \(metadata.depth)):")
            lines += registrations.map { key, details in "  \(key) -> \(details)" }
        }
    }

    static func describe(_ metadata: DependencyScopeMetadata) -> String {
        let container = metadata.containerType.map { inspectionTypeName($0) } ?? "<unbound>"
        let keys = metadata.explicitOverrideKeys.map { inspectionTypeName($0) }.sorted()
        let overrides = keys.isEmpty ? "<empty>" : keys.joined(separator: ", ")
        return """
        DependencyScope (context: \(metadata.context), default cache: \(metadata.defaultCachePolicy)):
          Container: \(container)
          Explicit overrides: \(overrides)
        """
    }
}

package func inspectionTypeName(_ type: Any.Type) -> String {
    // Swift reflection can include runtime addresses for private declaration contexts.
    String(reflecting: type).replacing(/\(unknown context at \$[0-9a-fA-F]+\)\./, with: "")
}
