/// An operation performed on each container in a scope's parent chain.
public protocol ContainerVisitor: Sendable {
    /// Visits one container. The visitor can accumulate state across calls.
    mutating func visit(_ container: any Container)
}

extension Container {
    /// Visits this container and its ancestors in dependency lookup order.
    ///
    /// The walk stops at a root or before revisiting a container in a cyclic
    /// parent chain. Visitor callbacks run synchronously, outside storage locks.
    public func accept(_ visitor: inout some ContainerVisitor) {
        walkScopes { container, _ in visitor.visit(container) }
    }

    /// Visits local registration metadata in dependency lookup order, starting at depth zero.
    ///
    /// Each container's storage is snapshotted separately. The walk stops before
    /// revisiting a container, and callbacks run synchronously outside storage locks.
    public func inspect(_ visitor: inout some ContainerMetadataVisitor) {
        inspectScopes { visitor.visit($0) }
    }

    @discardableResult
    func inspectScopes(_ visit: (ContainerMetadata) -> Void) -> Int? {
        walkScopes { container, depth in
            visit(ContainerMetadata(
                identity: ObjectIdentifier(container),
                containerType: type(of: container),
                depth: depth,
                registrations: container.storage.registrationMetadata()
            ))
        }
    }

    @discardableResult
    private func walkScopes(_ visit: (any Container, Int) -> Void) -> Int? {
        var current: (any Container)? = self
        // Keep visited scopes alive so a computed parent cannot reuse their identities.
        var visited: [ObjectIdentifier: (scope: any Container, depth: Int)] = [:]
        while let container = current {
            let identity = ObjectIdentifier(container)
            if let previous = visited[identity] {
                return previous.depth
            }
            let depth = visited.count
            visited[identity] = (container, depth)
            visit(container, depth)
            current = container.parent
        }
        return nil
    }
}

/// Builds a diagnostic report of visited scopes and the keys stored in each.
///
/// Each scope is inspected separately. Reading its keys does not run factories
/// or reveal stored values. Create a fresh visitor for each report.
public struct ContainerDescriptionVisitor: ContainerVisitor {
    private var lines: [String] = []

    /// Creates an empty report.
    public init() {}

    /// Appends the scope's type, depth, and alphabetically sorted key names.
    public mutating func visit(_ container: any Container) {
        let keys = container.storage.registeredKeyDescriptions().sorted()
        let header = "\(type(of: container)) (depth \(lines.count)):"
        let keyList = keys.isEmpty ? "<empty>" : keys.joined(separator: ", ")
        lines.append("\(header) \(keyList)")
    }

    /// The accumulated report in visit order. Access takes time proportional to
    /// the size of the report.
    public var description: String {
        lines.joined(separator: "\n")
    }
}

/// Checks that required service keys have factory registrations in the visited scopes.
///
/// The check uses key types and never runs factories. It finds registrations
/// made through `Container.register`, including those on parent scopes. It
/// does not inspect task-local overrides, defaults, or custom resolution logic.
/// Create a fresh visitor for each validation.
public struct RequiredKeysVisitor: ContainerVisitor {
    /// The required keys not yet found, in the order they were supplied.
    public private(set) var missingKeys: [any StorageKey.Type]

    /// Creates a visitor that checks the given service keys.
    public init(requiring keys: [any StorageKey.Type]) {
        self.missingKeys = keys
    }

    /// Removes keys registered in this scope from the list of missing keys.
    public mutating func visit(_ container: any Container) {
        missingKeys.removeAll { container.containsLocalRegistration($0) }
    }
}
