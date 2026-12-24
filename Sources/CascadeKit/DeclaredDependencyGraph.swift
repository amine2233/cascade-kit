extension Container {
    /// Captures the declared dependencies of factories in this scope and its ancestors.
    ///
    /// Each scope is snapshotted separately. Keep registrations and parent links
    /// stable during inspection. This operation does not resolve services.
    public func declaredDependencyGraph() -> DeclaredDependencyGraph {
        var scopes: [ContainerMetadata] = []
        let repeatedDepth = inspectScopes { scopes.append($0) }
        return DeclaredDependencyGraph(scopes: scopes, repeatedDepth: repeatedDepth)
    }
}

/// A point-in-time graph of direct, owner-relative factory requirements.
public struct DeclaredDependencyGraph: Sendable {
    /// The process-local identities of a registration's owner and service key.
    public struct NodeID: Sendable, Hashable {
        public let owner: ObjectIdentifier
        public let key: ObjectIdentifier
    }

    /// One factory registration, including any registration shadowed by a child.
    public struct Node: Sendable, Identifiable {
        public var id: NodeID {
            NodeID(owner: owner, key: ObjectIdentifier(registration.key))
        }

        public let owner: ObjectIdentifier
        public let depth: Int
        public let registration: RegistrationMetadata
    }

    /// A declaration that resolves to another registration in the snapshot.
    public struct Edge: Sendable, Equatable {
        public let source: NodeID
        public let target: NodeID
    }

    /// A gap in the declarations or a cycle found during inspection.
    public enum Diagnostic: Sendable {
        /// A factory did not declare its required keys.
        case unknownRequirements(NodeID)
        /// No factory for the key was found along the source owner's parent chain.
        case missingRegistration(source: NodeID, key: Any.Type)
        /// A declaration targets the same registration that declared it.
        case selfLoop(NodeID)
        /// A closed path of two or more registrations, with the first repeated at the end.
        case dependencyCycle([NodeID])
        /// The closed path of a cyclic parent chain, with the first repeated at the end.
        case hierarchyCycle([ObjectIdentifier])
    }

    /// Inspection findings and an ordering of the known graph, when it is acyclic.
    public struct Validation: Sendable {
        public let diagnostics: [Diagnostic]
        /// Dependencies precede their dependents. `nil` means a declared dependency
        /// cycle exists; other findings remain in `diagnostics` even with an order.
        public let dependencyFirstOrder: [NodeID]?
    }

    /// Distinct scopes, from starting scope to furthest ancestor.
    public let scopes: [ContainerMetadata]
    /// Factory registrations in depth order and then by key within each scope.
    public let nodes: [Node]
    /// The known edges from dependents to their dependencies. Access takes O(V + E) time.
    public var edges: [Edge] {
        targets.enumerated().flatMap { source, dependencies in
            dependencies.map { Edge(source: nodes[source].id, target: nodes[$0].id) }
        }
    }

    private let targets: [[Int]]
    private let declarationDiagnostics: [Diagnostic]

    fileprivate init(scopes: [ContainerMetadata], repeatedDepth: Int?) {
        self.scopes = scopes
        let nodes = scopes.flatMap { scope in
            scope.registrations.map { registration in
                (
                    label: inspectionTypeName(registration.key).utf8,
                    // Private declaration contexts can distinguish otherwise identical labels.
                    reflectedName: String(reflecting: registration.key).utf8,
                    registration: registration
                )
            }.sorted {
                // Swift String comparison can equate distinct Unicode spellings.
                if $0.label.elementsEqual($1.label) {
                    return $0.reflectedName.lexicographicallyPrecedes($1.reflectedName)
                }
                return $0.label.lexicographicallyPrecedes($1.label)
            }.map { Node(owner: scope.identity, depth: scope.depth, registration: $0.registration) }
        }
        self.nodes = nodes

        var registrationsByKey: [ObjectIdentifier: [Int]] = [:]
        for (index, node) in nodes.enumerated() {
            registrationsByKey[node.id.key, default: []].append(index)
        }

        var diagnostics: [Diagnostic] = []
        if let repeatedDepth {
            let cycle = scopes[repeatedDepth...].map(\.identity) + [scopes[repeatedDepth].identity]
            diagnostics.append(.hierarchyCycle(cycle))
        }
        targets = nodes.map { source in
            guard let requiredKeys = source.registration.requiredKeys else {
                diagnostics.append(.unknownRequirements(source.id))
                return []
            }
            var seen: Set<ObjectIdentifier> = []
            return requiredKeys.compactMap { key in
                let identity = ObjectIdentifier(key)
                guard seen.insert(identity).inserted else { return nil }
                let candidates = registrationsByKey[identity, default: []]
                if let target = candidates.first(where: { nodes[$0].depth >= source.depth }) {
                    return target
                }
                // Owners before the repeated scope have already searched the entire cycle.
                if let repeatedDepth, source.depth >= repeatedDepth,
                    let target = candidates.first(where: { nodes[$0].depth >= repeatedDepth })
                {
                    return target
                }
                diagnostics.append(.missingRegistration(source: source.id, key: key))
                return nil
            }.sorted()
        }
        declarationDiagnostics = diagnostics
    }

    /// Checks the declarations and computes a dependency-first order.
    /// The depth-first walk takes O(V + E) time, plus the size of its cycle witnesses.
    public func validate() -> Validation {
        var diagnostics = declarationDiagnostics
        var order: [NodeID] = []
        var finished = Set<Int>()
        var activePositions: [Int: Int] = [:]

        for root in nodes.indices where !finished.contains(root) {
            var path = [(node: root, nextEdge: 0)]
            activePositions[root] = 0
            while let frame = path.last {
                if frame.nextEdge == targets[frame.node].count {
                    path.removeLast()
                    activePositions.removeValue(forKey: frame.node)
                    finished.insert(frame.node)
                    order.append(nodes[frame.node].id)
                    continue
                }

                let target = targets[frame.node][frame.nextEdge]
                path[path.count - 1].nextEdge += 1
                if target == frame.node {
                    diagnostics.append(.selfLoop(nodes[target].id))
                } else if let cycleStart = activePositions[target] {
                    let cycle = path[cycleStart...].map { nodes[$0.node].id } + [nodes[target].id]
                    diagnostics.append(.dependencyCycle(cycle))
                } else if !finished.contains(target) {
                    activePositions[target] = path.count
                    path.append((node: target, nextEdge: 0))
                }
            }
        }

        let hasDependencyCycle = diagnostics.count > declarationDiagnostics.count
        return Validation(
            diagnostics: diagnostics, dependencyFirstOrder: hasDependencyCycle ? nil : order)
    }

    /// Renders the registered nodes and known edges as a Mermaid flowchart.
    public func mermaid() -> String {
        render(
            header: "flowchart TD",
            node: { index, label in
                let escaped = label
                    .replacing("#", with: "#35;")
                    .replacing("\"", with: "#quot;")
                    .replacing("&", with: "#38;")
                    .replacing("<", with: "#60;")
                    .replacing(">", with: "#62;")
                return "  n\(index)[\"\(escaped)\"]"
            },
            edge: { "  n\($0) --> n\($1)" }
        )
    }

    /// Renders the registered nodes and known edges as Graphviz DOT.
    public func graphvizDOT() -> String {
        render(
            header: "digraph Dependencies {",
            node: { index, label in
                let escaped = label.replacing("\\", with: "\\\\").replacing("\"", with: "\\\"")
                return "  n\(index) [label=\"\(escaped)\"];"
            },
            edge: { "  n\($0) -> n\($1);" }
        ) + "\n}"
    }

    private func render(
        header: String,
        node: (Int, String) -> String,
        edge: (Int, Int) -> String
    ) -> String {
        var lines = [header]
        lines += nodes.enumerated().map { index, registration in
            let label =
                "\(inspectionTypeName(registration.registration.key)) (depth \(registration.depth))"
            return node(index, label)
        }
        for (source, dependencies) in targets.enumerated() {
            lines += dependencies.map { edge(source, $0) }
        }
        return lines.joined(separator: "\n")
    }
}
