import CascadeKit
import SwiftGraph

enum Fixture: String, CaseIterable {
    case acyclic
    case cyclic

    var expectsCycle: Bool { self == .cyclic }

    func snapshot() -> DeclaredDependencyGraph {
        let app = AppScope()
        switch self {
        case .acyclic:
            let request = RequestScope(application: app)
            app.register(DatabaseKey.self, requires: [], inspectionOnlyFactory)
            app.register(RepositoryKey.self, requires: [DatabaseKey.self], inspectionOnlyFactory)
            request.register(DatabaseKey.self, requires: [], inspectionOnlyFactory)
            return request.declaredDependencyGraph()
        case .cyclic:
            app.register(DatabaseKey.self, requires: [RepositoryKey.self], inspectionOnlyFactory)
            app.register(RepositoryKey.self, requires: [DatabaseKey.self], inspectionOnlyFactory)
            return app.declaredDependencyGraph()
        }
    }

    private func inspectionOnlyFactory(_: any Container) -> String {
        fatalError("Fixture factories must not be resolved")
    }
}

enum DatabaseKey: StorageKey { typealias Value = String }
enum RepositoryKey: StorageKey { typealias Value = String }

struct SwiftGraphImport {
    let graph: UnweightedGraph<Int>
    let vertexByNodeID: [DeclaredDependencyGraph.NodeID: Int]

    init(_ snapshot: DeclaredDependencyGraph) {
        let graph = UnweightedGraph(vertices: Array(snapshot.nodes.indices))
        let vertexByNodeID = Dictionary(
            uniqueKeysWithValues: snapshot.nodes.enumerated().map { ($0.element.id, $0.offset) }
        )
        for edge in snapshot.edges {
            guard let source = vertexByNodeID[edge.source],
                let target = vertexByNodeID[edge.target]
            else {
                preconditionFailure("Snapshot edge references an unregistered node")
            }
            graph.addEdge(fromIndex: source, toIndex: target, directed: true)
        }
        self.graph = graph
        self.vertexByNodeID = vertexByNodeID
    }
}

struct CycleComparison {
    let cascadeKitHasCycle: Bool
    let swiftGraphCycle: [Int]?

    var swiftGraphHasCycle: Bool { swiftGraphCycle != nil }

    init(_ snapshot: DeclaredDependencyGraph) {
        cascadeKitHasCycle = snapshot.validate().dependencyFirstOrder == nil
        swiftGraphCycle = SwiftGraphImport(snapshot).graph.detectCycles().first
    }
}
