import CascadeKit
import Testing

@Suite
struct ContainerVisitorTests {
    private enum AppKey: StorageKey { typealias Value = String }
    private enum RequestKey: StorageKey { typealias Value = String }
    private enum DirectKey: StorageKey { typealias Value = String }

    private enum OtherFeature {
        enum AppKey: StorageKey { typealias Value = String }
    }

    private struct RecordingVisitor: ContainerVisitor {
        var containers: [ObjectIdentifier] = []
        var keysByScope: [[String]] = []

        mutating func visit(_ container: any Container) {
            containers.append(ObjectIdentifier(container))
            keysByScope.append(container.storage.registeredKeyDescriptions().sorted())
        }
    }

    private struct CountingVisitor: ContainerVisitor {
        var count = 0

        mutating func visit(_ container: any Container) {
            count += 1
        }
    }

    private final class CustomScope: Container {
        let storage = ServiceStorage()
        var parent: (any Container)? {
            self
        }
    }

    @Test
    func appScopeIsVisitedOnce() {
        let app = AppScope()
        app.register(AppKey.self) { _ in "app" }

        var visitor = RecordingVisitor()
        app.accept(&visitor)

        #expect(visitor.containers == [ObjectIdentifier(app)])
        #expect(visitor.keysByScope == [["AppKey"]])
    }

    @Test
    func requestVisitsLeafFirstAndReportsLocalKeys() {
        let app = AppScope()
        app.register(AppKey.self) { _ in "app" }
        let request = RequestScope(application: app)
        request.register(RequestKey.self) { _ in "request" }
        request.register(AppKey.self) { _ in "shadowed" }

        var visitor = RecordingVisitor()
        request.accept(&visitor)

        #expect(visitor.containers == [ObjectIdentifier(request), ObjectIdentifier(app)])
        #expect(visitor.keysByScope == [["AppKey", "RequestKey"], ["AppKey"]])
    }

    @Test
    func customVisitorAccumulatesAcrossScopes() {
        let request = RequestScope(application: AppScope())
        var visitor = CountingVisitor()

        request.accept(&visitor)

        #expect(visitor.count == 2)
    }

    @Test
    func existentialCustomContainerStopsAtRepeatedScope() {
        let scope: any Container = CustomScope()
        var visitor = RecordingVisitor()

        scope.accept(&visitor)

        #expect(visitor.containers == [ObjectIdentifier(scope)])
    }

    @Test
    func descriptionSortsKeysAndMarksEmptyScopesWithoutBuildingServices() {
        let app = AppScope()
        app.register(RequestKey.self, lifetime: .transient) { _ in
            Issue.record("Inspection built a transient")
            return "transient"
        }
        app.register(AppKey.self) { _ in
            Issue.record("Inspection built a singleton")
            return "singleton"
        }
        let request = RequestScope(application: app)
        var visitor = ContainerDescriptionVisitor()

        request.accept(&visitor)

        #expect(visitor.description == """
        RequestScope (depth 0): <empty>
        AppScope (depth 1): AppKey, RequestKey
        """)
    }

    @Test
    func keyDescriptionsFollowStorageLifecycle() {
        let app = AppScope()
        app.register(AppKey.self) { _ in "original" }
        app.register(AppKey.self, lifetime: .transient) { _ in "replacement" }
        app.storage.set(DirectKey.self, to: "direct")

        #expect(app.storage.registeredKeyDescriptions().sorted() == ["AppKey", "DirectKey"])
        app.storage.removeValue(for: DirectKey.self)
        #expect(app.storage.registeredKeyDescriptions() == ["AppKey"])
        app.shutdown()
        #expect(app.storage.registeredKeyDescriptions().isEmpty)
    }

    @Test
    func requiredKeysCheckLocalAndParentRegistrationsWithoutBuildingServices() {
        let app = AppScope()
        app.register(AppKey.self) { _ in
            Issue.record("Validation built a singleton")
            return "app"
        }
        let request = RequestScope(application: app)
        request.register(RequestKey.self, lifetime: .transient) { _ in
            Issue.record("Validation built a transient")
            return "request"
        }
        var visitor = RequiredKeysVisitor(requiring: [RequestKey.self, AppKey.self])

        request.accept(&visitor)

        #expect(visitor.missingKeys.isEmpty)
    }

    @Test
    func requiredKeysMatchByTypeAndIgnoreDirectStorageEntries() {
        let app = AppScope()
        app.register(AppKey.self) { _ in "app" }
        app.storage.set(DirectKey.self, to: "direct")
        var visitor = RequiredKeysVisitor(requiring: [OtherFeature.AppKey.self, AppKey.self, DirectKey.self])

        app.accept(&visitor)

        #expect(visitor.missingKeys.map(ObjectIdentifier.init) == [
            ObjectIdentifier(OtherFeature.AppKey.self),
            ObjectIdentifier(DirectKey.self)
        ])
    }
}
