import CascadeKit
import Synchronization
import Testing

@Suite
struct DeclaredDependencyGraphTests {
    private enum ValueKey: DependencyKey { static let liveValue = "default" }
    private enum CountKey: StorageKey { typealias Value = Int }
    private enum ConsumerKey: StorageKey { typealias Value = String }
    private enum SingletonKey: StorageKey { typealias Value = String }
    private enum TransientKey: StorageKey { typealias Value = String }
    private enum AmbientSingletonKey: StorageKey { typealias Value = String }
    private enum AmbientTransientKey: StorageKey { typealias Value = String }
    private enum ChildOnlyKey: StorageKey { typealias Value = String }
    private enum BranchAKey: StorageKey { typealias Value = String }
    private enum BranchBKey: StorageKey { typealias Value = String }
    private class BaseKey: StorageKey { typealias Value = String }
    private final class ChildKey: BaseKey {}
    private enum MissingKey: DependencyKey {
        static var liveValue: String {
            Issue.record("Inspection evaluated a default")
            return "default"
        }
    }

    private final class CustomResolverScope: Container {
        let storage = ServiceStorage()
        let parent: (any Container)?

        init(parent: any Container) {
            self.parent = parent
        }

        func resolveIfRegistered<Key: StorageKey>(_ key: Key.Type) -> Key.Value? {
            Issue.record("Inspection invoked custom resolution")
            return "custom" as? Key.Value
        }
    }

    private final class LinkedScope: Container {
        let storage = ServiceStorage()
        let next = Mutex<(any Container)?>(nil)
        let parentReads = Mutex(0)

        var parent: (any Container)? {
            parentReads.withLock { $0 += 1 }
            return next.withLock { $0 }
        }
    }

    @Test
    func metadataDistinguishesUnknownFromKnownLeafAndTracksReplacementAndRemoval() throws {
        let app = AppScope()
        let legacyRegister:
            (
                ValueKey.Type, ServiceLifetime, (@Sendable (String) -> Void)?,
                @escaping @Sendable (any Container) -> String
            ) -> Void = app.register
        legacyRegister(ValueKey.self, .singleton, nil) { _ in "legacy" }
        app.register(ConsumerKey.self) { _ in "legacy trailing closure" }
        let original = app.declaredDependencyGraph()
        let legacy = try node(ValueKey.self, owner: app, in: original)
        #expect(legacy.registration.requiredKeys == nil)
        #expect(
            original.validate().diagnostics.contains {
                if case .unknownRequirements(legacy.id) = $0 { return true }
                return false
            })

        app.register(ValueKey.self, lifetime: .transient, requires: []) { _ in "leaf" }
        let replacement = app.declaredDependencyGraph()
        let leaf = try node(ValueKey.self, owner: app, in: replacement)
        #expect(leaf.id == legacy.id)
        #expect(leaf.registration.lifetime == .transient)
        #expect(leaf.registration.requiredKeys?.isEmpty == true)
        #expect(legacy.registration.requiredKeys == nil)
        #expect(
            try node(ConsumerKey.self, owner: app, in: replacement).registration.requiredKeys == nil)
        app.shutdown()
        #expect(app.declaredDependencyGraph().nodes.isEmpty)
    }

    @Test
    func typedFactoryDeclaresAndUsesItsHeterogeneousRequirementsLazily() throws {
        let app = AppScope()
        let factoryCalls = Mutex(0)
        let shutdowns = Mutex<[String]>([])
        app.register(ValueKey.self, requires: []) { _ in "value" }
        app.register(CountKey.self, requires: []) { _ in 42 }
        app.register(
            ConsumerKey.self, requires: ValueKey.self, CountKey.self,
            onShutdown: { value in
                shutdowns.withLock { $0.append(value) }
            }
        ) { value, count in
            factoryCalls.withLock { $0 += 1 }
            return "\(value):\(count + 1)"
        }

        let graph = app.declaredDependencyGraph()
        let factory = try node(ConsumerKey.self, owner: app, in: graph)
        #expect(
            factory.registration.requiredKeys?.map(ObjectIdentifier.init) == [
                ObjectIdentifier(ValueKey.self), ObjectIdentifier(CountKey.self),
            ])
        #expect(factoryCalls.withLock { $0 } == 0)
        #expect(graph.validate().diagnostics.isEmpty)
        #expect(app.make(ConsumerKey.self) == "value:43")
        #expect(app.make(ConsumerKey.self) == "value:43")
        #expect(factoryCalls.withLock { $0 } == 1)
        app.shutdown()
        #expect(shutdowns.withLock { $0 } == ["value:43"])
    }

    @Test
    func typedRequirementsUseGenericKeysAndManualRequirementsUseSuppliedIdentities() throws {
        let app = AppScope()
        let key: BaseKey.Type = ChildKey.self
        app.register(BaseKey.self, requires: []) { _ in "base" }
        app.register(ConsumerKey.self, requires: key, key) { first, second in
            "\(first):\(second)"
        }
        app.register(TransientKey.self, requires: [key]) { _ in
            Issue.record("Graph inspection ran the manual factory")
            return "manual"
        }

        let graph = app.declaredDependencyGraph()
        let base = try node(BaseKey.self, owner: app, in: graph)
        let typed = try node(ConsumerKey.self, owner: app, in: graph)
        let manual = try node(TransientKey.self, owner: app, in: graph)
        #expect(
            typed.registration.requiredKeys?.map(ObjectIdentifier.init) == [base.id.key, base.id.key])
        #expect(graph.edges.contains { $0.source == typed.id && $0.target == base.id })
        let diagnostics = graph.validate().diagnostics
        try #require(diagnostics.count == 1)
        guard case .missingRegistration(let source, let missing) = diagnostics[0] else {
            Issue.record("Expected only the missing requirement for the manually declared key")
            return
        }
        #expect(source == manual.id)
        #expect(ObjectIdentifier(missing) == ObjectIdentifier(ChildKey.self))
        #expect(app.make(ConsumerKey.self) == "base:base")
    }

    @Test
    func graphUsesTheFactoryOwnerEvenWhenAChildShadowsAKey() throws {
        let app = AppScope()
        let child = RequestScope(application: app)
        app.register(ValueKey.self, requires: []) { _ in "parent" }
        child.register(ValueKey.self, requires: []) { _ in "child" }
        child.register(ChildOnlyKey.self, requires: []) { _ in "local" }
        app.register(ConsumerKey.self, requires: [ValueKey.self, ChildOnlyKey.self]) { _ in
            "parent consumer"
        }
        child.register(ConsumerKey.self, requires: [ValueKey.self]) { _ in "child consumer" }

        let graph = child.declaredDependencyGraph()
        let parentValue = try node(ValueKey.self, owner: app, in: graph)
        let childValue = try node(ValueKey.self, owner: child, in: graph)
        let parentConsumer = try node(ConsumerKey.self, owner: app, in: graph)
        let childConsumer = try node(ConsumerKey.self, owner: child, in: graph)
        #expect(parentValue.id != childValue.id)
        #expect(graph.edges.count == 2)
        #expect(graph.edges.contains { $0.source == parentConsumer.id && $0.target == parentValue.id })
        #expect(graph.edges.contains { $0.source == childConsumer.id && $0.target == childValue.id })
        let report = graph.validate()
        #expect(report.diagnostics.count == 1)
        guard case .missingRegistration(let source, let key) = try #require(report.diagnostics.first)
        else {
            Issue.record("Expected a missing parent requirement")
            return
        }
        #expect(source == parentConsumer.id)
        #expect(ObjectIdentifier(key) == ObjectIdentifier(ChildOnlyKey.self))
    }

    @Test
    func inheritedTypedLookupsAndAmbientLookupsFollowTheirRespectiveContexts() throws {
        let app = AppScope()
        let child = RequestScope(application: app)
        app.register(ValueKey.self, requires: []) { _ in "parent" }
        child.register(ValueKey.self, requires: []) { _ in "child" }
        app.register(SingletonKey.self, requires: ValueKey.self) { $0 }
        app.register(TransientKey.self, lifetime: .transient, requires: ValueKey.self) { $0 }
        app.register(AmbientSingletonKey.self) { _ in DependencyValues.current[ValueKey.self] }
        app.register(AmbientTransientKey.self, lifetime: .transient) { _ in
            DependencyValues.current[ValueKey.self]
        }

        let graph = child.declaredDependencyGraph()
        let parentValue = try node(ValueKey.self, owner: app, in: graph)
        let typedSingleton = try node(SingletonKey.self, owner: app, in: graph)
        let typedTransient = try node(TransientKey.self, owner: app, in: graph)
        #expect(Set(graph.edges.map(\.source)) == [typedSingleton.id, typedTransient.id])
        #expect(graph.edges.allSatisfy { $0.target == parentValue.id })

        withDependencies {
            $0.container = child
        } operation: {
            #expect(child.make(AmbientTransientKey.self) == "child")
        }
        withDependencies {
            $0.container = child
            $0[ValueKey.self] = "override"
        } operation: {
            #expect(child.make(SingletonKey.self) == "parent")
            #expect(child.make(TransientKey.self) == "parent")
            #expect(child.make(AmbientSingletonKey.self) == "parent")
            #expect(child.make(AmbientTransientKey.self) == "override")
        }
    }

    @Test
    func diamondOrdersEachRegistrationOnceAndDependenciesFirst() throws {
        let app = AppScope()
        app.register(ValueKey.self, requires: []) { _ in "leaf" }
        app.register(BranchAKey.self, requires: [ValueKey.self]) { _ in "left" }
        app.register(BranchBKey.self, requires: [ValueKey.self]) { _ in "right" }
        app.register(ConsumerKey.self, requires: [BranchAKey.self, BranchBKey.self]) { _ in "top" }

        let graph = app.declaredDependencyGraph()
        let report = graph.validate()
        #expect(report.diagnostics.isEmpty)
        let order = try #require(report.dependencyFirstOrder)
        #expect(order.count == 4)
        #expect(Set(order) == Set(graph.nodes.map(\.id)))
        #expect(graph.edges.count == 4)
        for edge in graph.edges {
            let source = try #require(order.firstIndex(of: edge.source))
            let target = try #require(order.firstIndex(of: edge.target))
            #expect(target < source)
        }
    }

    @Test
    func selfLoopAndMultiNodeCycleHaveDistinctDiagnosticsAndNoOrdering() throws {
        let app = AppScope()
        app.register(ValueKey.self, requires: [ValueKey.self]) { _ in "self" }
        let selfGraph = app.declaredDependencyGraph()
        let selfNode = try node(ValueKey.self, owner: app, in: selfGraph)
        let selfReport = selfGraph.validate()
        #expect(selfReport.dependencyFirstOrder == nil)
        #expect(selfReport.diagnostics.count == 1)
        guard case .selfLoop(let id) = try #require(selfReport.diagnostics.first) else {
            Issue.record("Expected a self-loop")
            return
        }
        #expect(id == selfNode.id)

        app.register(ValueKey.self, requires: [ConsumerKey.self]) { _ in "one" }
        app.register(ConsumerKey.self, requires: [ValueKey.self]) { _ in "two" }
        let cycleGraph = app.declaredDependencyGraph()
        let consumer = try node(ConsumerKey.self, owner: app, in: cycleGraph)
        let cycleReport = cycleGraph.validate()
        #expect(cycleReport.dependencyFirstOrder == nil)
        #expect(cycleReport.diagnostics.count == 1)
        guard case .dependencyCycle(let path) = try #require(cycleReport.diagnostics.first) else {
            Issue.record("Expected a declared dependency cycle")
            return
        }
        #expect(path.count == 3)
        #expect(path.first == path.last)
        #expect(Set(path) == [selfNode.id, consumer.id])
    }

    @Test
    func inspectionIgnoresRuntimeMechanismsAndKeepsMetadataGapsVisibleAlongsideOrder() throws {
        let app = AppScope()
        let scope = CustomResolverScope(parent: app)
        app.register(
            ValueKey.self, requires: [],
            onShutdown: { _ in
                Issue.record("Inspection ran a shutdown hook")
            }
        ) { _ in "initialized" }
        #expect(app.make(ValueKey.self) == "initialized")

        scope.storage.set(MissingKey.self, to: "direct")
        scope.register(ConsumerKey.self, requires: [MissingKey.self]) { _ in
            Issue.record("Inspection ran a factory")
            return "factory"
        }
        scope.register(TransientKey.self, lifetime: .transient) { _ in
            Issue.record("Inspection ran a transient factory")
            return DependencyValues.current[MissingKey.self]
        }

        let graph = withDependencies {
            $0.container = scope
            $0[MissingKey.self] = "override"
        } operation: {
            let snapshot = scope.declaredDependencyGraph()
            _ = snapshot.validate()
            _ = snapshot.mermaid()
            _ = snapshot.graphvizDOT()
            return snapshot
        }
        let consumer = try node(ConsumerKey.self, owner: scope, in: graph)
        let transient = try node(TransientKey.self, owner: scope, in: graph)
        let report = graph.validate()
        #expect(report.diagnostics.count == 2)
        #expect(
            report.diagnostics.contains {
                if case .missingRegistration(let source, let key) = $0 {
                    return source == consumer.id && key == MissingKey.self
                }
                return false
            })
        #expect(
            report.diagnostics.contains {
                if case .unknownRequirements(transient.id) = $0 { return true }
                return false
            })
        #expect(graph.edges.isEmpty)
        #expect(graph.nodes.count == 3)
        #expect(report.dependencyFirstOrder?.count == 3)
    }

    @Test
    func cyclicParentChainIsWalkedOnceAndIsNotADeclaredCycle() throws {
        let leaf = LinkedScope()
        let first = LinkedScope()
        let second = LinkedScope()
        leaf.next.withLock { $0 = first }
        first.next.withLock { $0 = second }
        second.next.withLock { $0 = first }
        defer { second.next.withLock { $0 = nil } }
        first.register(ValueKey.self, requires: []) { _ in "reachable after wrapping" }
        leaf.register(ChildOnlyKey.self, requires: []) { _ in "unreachable from the cycle" }
        second.register(ConsumerKey.self, requires: [ValueKey.self, ChildOnlyKey.self]) { _ in
            "consumer"
        }

        let graph = leaf.declaredDependencyGraph()
        let consumer = try node(ConsumerKey.self, owner: second, in: graph)
        let value = try node(ValueKey.self, owner: first, in: graph)
        #expect(
            graph.scopes.map(\.identity) == [
                ObjectIdentifier(leaf), ObjectIdentifier(first), ObjectIdentifier(second),
            ])
        #expect([leaf, first, second].map { $0.parentReads.withLock { $0 } } == [1, 1, 1])
        #expect(graph.edges.count == 1)
        #expect(graph.edges.contains { $0.source == consumer.id && $0.target == value.id })

        let report = graph.validate()
        #expect(report.diagnostics.count == 2)
        #expect(
            report.diagnostics.contains {
                if case .hierarchyCycle(let path) = $0 {
                    return path == [
                        ObjectIdentifier(first), ObjectIdentifier(second), ObjectIdentifier(first),
                    ]
                }
                return false
            })
        #expect(
            report.diagnostics.contains {
                if case .missingRegistration(let source, let key) = $0 {
                    return source == consumer.id && key == ChildOnlyKey.self
                }
                return false
            })
        #expect(report.dependencyFirstOrder?.count == 3)
    }

    @Test
    func exportsUseStableIDsAndDirectedEdgesForShadowedNodes() {
        let first = exportFixture(reverse: false)
        let second = exportFixture(reverse: true)
        let firstGraph = first.declaredDependencyGraph()
        let secondGraph = second.declaredDependencyGraph()
        #expect(firstGraph.nodes.map(\.id) != secondGraph.nodes.map(\.id))
        #expect(firstGraph.mermaid() == secondGraph.mermaid())
        #expect(firstGraph.graphvizDOT() == secondGraph.graphvizDOT())
        #expect(
            firstGraph.mermaid() == """
                flowchart TD
                  n0["CascadeKitTests.DeclaredDependencyGraphTests.ConsumerKey (depth 0)"]
                  n1["CascadeKitTests.DeclaredDependencyGraphTests.ValueKey (depth 0)"]
                  n2["CascadeKitTests.DeclaredDependencyGraphTests.ConsumerKey (depth 1)"]
                  n3["CascadeKitTests.DeclaredDependencyGraphTests.ValueKey (depth 1)"]
                  n0 --> n1
                  n2 --> n3
                """)
        #expect(
            firstGraph.graphvizDOT() == """
                digraph Dependencies {
                  n0 [label="CascadeKitTests.DeclaredDependencyGraphTests.ConsumerKey (depth 0)"];
                  n1 [label="CascadeKitTests.DeclaredDependencyGraphTests.ValueKey (depth 0)"];
                  n2 [label="CascadeKitTests.DeclaredDependencyGraphTests.ConsumerKey (depth 1)"];
                  n3 [label="CascadeKitTests.DeclaredDependencyGraphTests.ValueKey (depth 1)"];
                  n0 -> n1;
                  n2 -> n3;
                }
                """)
    }

    private enum Café: StorageKey { typealias Value = String }
    private enum Café: StorageKey { typealias Value = String }

    @Test
    func exportsDistinguishCanonicallyEquivalentKeyNames() throws {
        let composed = Café.self
        let decomposed = Café.self
        #expect(ObjectIdentifier(composed) != ObjectIdentifier(decomposed))

        let first = AppScope()
        first.register(composed, requires: []) { _ in "composed" }
        first.register(decomposed, requires: []) { _ in "decomposed" }
        first.register(ConsumerKey.self, requires: [composed]) { _ in "consumer" }

        let second = AppScope()
        second.register(ConsumerKey.self, requires: [composed]) { _ in "consumer" }
        second.register(decomposed, requires: []) { _ in "decomposed" }
        second.register(composed, requires: []) { _ in "composed" }

        let prefix = "CascadeKitTests.DeclaredDependencyGraphTests."
        let expectedMermaid = """
            flowchart TD
              n0["\(prefix)Cafe\u{0301} (depth 0)"]
              n1["\(prefix)Caf\u{00E9} (depth 0)"]
              n2["\(prefix)ConsumerKey (depth 0)"]
              n2 --> n1
            """
        let expectedDOT = """
            digraph Dependencies {
              n0 [label="\(prefix)Cafe\u{0301} (depth 0)"];
              n1 [label="\(prefix)Caf\u{00E9} (depth 0)"];
              n2 [label="\(prefix)ConsumerKey (depth 0)"];
              n2 -> n1;
            }
            """
        for app in [first, second] {
            let graph = app.declaredDependencyGraph()
            let edge = try #require(graph.edges.first)
            #expect(graph.edges.count == 1)
            #expect(edge.target.key == ObjectIdentifier(composed))
            #expect(graph.mermaid().utf8.elementsEqual(expectedMermaid.utf8))
            #expect(graph.graphvizDOT().utf8.elementsEqual(expectedDOT.utf8))
        }
    }

    private func exportFixture(reverse: Bool) -> RequestScope {
        let app = AppScope()
        let child = RequestScope(application: app)
        for scope in [app as any Container, child] {
            if reverse {
                scope.register(ValueKey.self, requires: []) { _ in "value" }
                scope.register(ConsumerKey.self, requires: ValueKey.self) { $0 }
            } else {
                scope.register(ConsumerKey.self, requires: ValueKey.self) { $0 }
                scope.register(ValueKey.self, requires: []) { _ in "value" }
            }
        }
        return child
    }

    private func node(
        _ key: Any.Type, owner: any Container, in graph: DeclaredDependencyGraph
    ) throws -> DeclaredDependencyGraph.Node {
        try #require(
            graph.nodes.first { $0.owner == ObjectIdentifier(owner) && $0.registration.key == key })
    }
}
