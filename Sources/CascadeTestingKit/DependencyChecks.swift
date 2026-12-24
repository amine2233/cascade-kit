import CascadeKit

/// The results of looking for required factory registrations in a container chain.
public struct RegistrationCheck: Sendable {
    /// The outcome for one required key.
    public struct Requirement: Sendable {
        /// The exact key metatype requested by the caller, erased to carry its identity.
        public let key: Any.Type
        /// Metadata for the nearest scope with a registration, if found.
        public let owner: ContainerMetadata?
    }

    /// The searched scopes, from the starting container to its furthest ancestor.
    public let searchedScopes: [ContainerMetadata]
    /// One outcome per required key, in input order.
    public let requirements: [Requirement]

    /// One actionable message per missing registration, in requirement order.
    public var diagnostics: [String] {
        let chain = searchedScopes.map {
            "\(inspectionTypeName($0.containerType)) (depth \($0.depth))"
        }.joined(separator: " -> ")
        return requirements.compactMap { requirement in
            guard requirement.owner == nil else { return nil }
            let key = inspectionTypeName(requirement.key)
            return
                "Missing factory registration for \(key). Searched \(chain). Register the key in one of these scopes."
        }
    }
}

/// The results of checking required explicit overrides in a dependency scope.
public struct OverrideCheck: Sendable {
    /// Required key metatypes with no explicit binding, in input order.
    public let missingKeys: [any DependencyKey.Type]

    /// One actionable message per missing override, in requirement order.
    public var diagnostics: [String] {
        missingKeys.map { key in
            let name = inspectionTypeName(key)
            return
                "Missing explicit override for \(name). Set it in withScope(overrides:) or an outer dependency scope."
        }
    }
}

extension CascadeTesting {
    /// Checks stored factory registrations from `container` through its parent chain in lookup order.
    ///
    /// Matches the exact key metatypes supplied. This check does not resolve services
    /// or account for custom `Container.resolveIfRegistered` implementations.
    public static func checkRegistrations(
        _ keys: [any StorageKey.Type],
        in container: any Container
    ) -> RegistrationCheck {
        var visitor = RegistrationVisitor()
        container.inspect(&visitor)
        let requirements = keys.map { key in
            RegistrationCheck.Requirement(key: key, owner: visitor.owners[ObjectIdentifier(key)])
        }
        return RegistrationCheck(searchedScopes: visitor.scopes, requirements: requirements)
    }

    /// Checks for explicit bindings, including inherited overrides and overrides set to `nil`.
    public static func checkOverrides(
        _ keys: [any DependencyKey.Type],
        in scope: DependencyScope = .current
    ) -> OverrideCheck {
        let explicitKeys = Set(scope.metadata.explicitOverrideKeys.map(ObjectIdentifier.init))
        return OverrideCheck(missingKeys: keys.filter { !explicitKeys.contains(ObjectIdentifier($0)) })
    }
}

private struct RegistrationVisitor: ContainerMetadataVisitor {
    var scopes: [ContainerMetadata] = []
    var owners: [ObjectIdentifier: ContainerMetadata] = [:]

    mutating func visit(_ metadata: ContainerMetadata) {
        scopes.append(metadata)
        for registration in metadata.registrations {
            let key = ObjectIdentifier(registration.key)
            if owners[key] == nil {
                owners[key] = metadata
            }
        }
    }
}
