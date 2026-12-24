import CascadeKit
import SwiftGraph
import Testing

@testable import swiftgraph_validation

@Test(arguments: Fixture.allCases)
func bothValidatorsReportTheExpectedCycleStatus(_ fixture: Fixture) {
    let comparison = CycleComparison(fixture.snapshot())

    #expect(comparison.cascadeKitHasCycle == fixture.expectsCycle)
    #expect(comparison.swiftGraphHasCycle == fixture.expectsCycle)
}

@Test
func importPreservesDistinctRegistrationsAndDirectedEdges() throws {
    let snapshot = Fixture.acyclic.snapshot()
    let imported = SwiftGraphImport(snapshot)
    let databaseKey = ObjectIdentifier(DatabaseKey.self)
    let childDatabase = try #require(
        snapshot.nodes.first { $0.id.key == databaseKey && $0.depth == 0 })
    let parentDatabase = try #require(
        snapshot.nodes.first { $0.id.key == databaseKey && $0.depth == 1 })
    let edge = try #require(snapshot.edges.first)
    let childVertex = try #require(imported.vertexByNodeID[childDatabase.id])
    let parentVertex = try #require(imported.vertexByNodeID[parentDatabase.id])
    let sourceVertex = try #require(imported.vertexByNodeID[edge.source])

    #expect(imported.graph.vertices.count == snapshot.nodes.count)
    #expect(imported.graph.vertices.contains(childVertex))
    #expect(childVertex != parentVertex)
    #expect(imported.graph.edgesForIndex(childVertex).isEmpty)
    #expect(snapshot.edges.count == 1)
    #expect(edge.target == parentDatabase.id)
    let importedEdge = try #require(imported.graph.edgesForIndex(sourceVertex).first)
    #expect(importedEdge.u == sourceVertex)
    #expect(importedEdge.v == parentVertex)
    #expect(importedEdge.directed)
    #expect(imported.graph.edgeCount == 1)
    #expect(!imported.graph.edgeExists(fromIndex: parentVertex, toIndex: sourceVertex))
}

@Test
func swiftGraphCycleIsAClosedPathOfDeclaredEdges() throws {
    let snapshot = Fixture.cyclic.snapshot()
    let cycle = try #require(CycleComparison(snapshot).swiftGraphCycle)
    let declaredEdges = snapshot.edges

    #expect(cycle.first == cycle.last)
    #expect(Set(cycle).count >= 2)
    for (source, target) in zip(cycle, cycle.dropFirst()) {
        #expect(
            declaredEdges.contains {
                $0.source == snapshot.nodes[source].id && $0.target == snapshot.nodes[target].id
            })
    }
}
