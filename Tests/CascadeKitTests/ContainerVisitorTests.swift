import CascadeKit
import Synchronization
import Testing

@Suite
struct ContainerVisitorTests {
    private enum AppKey: StorageKey { typealias Value = String }
    private enum RequestKey: StorageKey { typealias Value = String }
    private enum DirectKey: StorageKey { typealias Value = String }
    private enum LazyKey: StorageKey { typealias Value = String }

    private enum OtherFeature {
        enum AppKey: StorageKey { typealias Value = Int }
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
        let enclosing: (any Container)?

        init(enclosing: (any Container)? = nil) {
            self.enclosing = enclosing
        }

        var parent: (any Container)? {
            enclosing ?? self
        }
    }

    private struct MetadataRecorder: ContainerMetadataVisitor {
        var scopes: [ContainerMetadata] = []

        mutating func visit(_ metadata: ContainerMetadata) {
            scopes.append(metadata)
        }
    }

    private struct StorageReadingVisitor: ContainerMetadataVisitor {
        let storages: [ObjectIdentifier: ServiceStorage]
        var keysByScope: [[String]] = []

        mutating func visit(_ metadata: ContainerMetadata) {
            if let storage = storages[metadata.identity] {
                keysByScope.append(storage.registeredKeyDescriptions())
            }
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

    @Test
    func metadataDescribesLocalRegistrationsInLookupOrder() throws {
        let app = AppScope()
        let request = RequestScope(application: app)
        app.register(AppKey.self) { _ in "app" }
        app.register(OtherFeature.AppKey.self) { _ in 42 }
        request.register(AppKey.self, lifetime: .transient, onShutdown: { _ in }) { _ in "shadow" }
        request.storage.set(DirectKey.self, to: "direct")

        var visitor = MetadataRecorder()
        request.inspect(&visitor)

        #expect(visitor.scopes.map(\.depth) == [0, 1])
        #expect(visitor.scopes.map(\.identity) == [ObjectIdentifier(request), ObjectIdentifier(app)])
        let leaf = try #require(visitor.scopes.first)
        let root = try #require(visitor.scopes.last)
        #expect(ObjectIdentifier(leaf.containerType) == ObjectIdentifier(RequestScope.self))
        #expect(ObjectIdentifier(root.containerType) == ObjectIdentifier(AppScope.self))
        #expect(leaf.registrations.count == 1)
        let shadow = try #require(leaf.registrations.first)
        #expect(ObjectIdentifier(shadow.key) == ObjectIdentifier(AppKey.self))
        #expect(ObjectIdentifier(shadow.serviceType) == ObjectIdentifier(String.self))
        #expect(shadow.lifetime == .transient)
        #expect(shadow.hasShutdownHook)
        #expect(root.registrations.count == 2)
        let original = try #require(root.registrations.first { $0.key == AppKey.self })
        #expect(ObjectIdentifier(original.serviceType) == ObjectIdentifier(String.self))
        #expect(original.lifetime == .singleton)
        #expect(!original.hasShutdownHook)
        let sameShortName = try #require(
            root.registrations.first { $0.key == OtherFeature.AppKey.self })
        #expect(String(describing: original.key) == String(describing: sameShortName.key))
        #expect(ObjectIdentifier(sameShortName.serviceType) == ObjectIdentifier(Int.self))
    }

#if compiler(>=6.2)
    private enum IsolatedRegistrationKey: @MainActor StorageKey {
        typealias Value = String
    }

    @Test
    @MainActor
    func metadataPreservesIsolatedKeyIdentityAcrossActors() async throws {
        let app = AppScope()
        app.register(IsolatedRegistrationKey.self) { _ in "isolated" }
        var visitor = MetadataRecorder()
        app.inspect(&visitor)
        let registration = try #require(visitor.scopes.first?.registrations.first)

        let identity = await Task.detached {
            let keyPath: KeyPath<RegistrationMetadata, Any.Type> = \.key
            return ObjectIdentifier(registration[keyPath: keyPath])
        }.value
        #expect(identity == ObjectIdentifier(IsolatedRegistrationKey.self))
    }
#endif

    @Test
    func registrationMetadataFollowsReplacementAndDrain() throws {
        let app = AppScope()
        app.register(AppKey.self, onShutdown: { _ in }) { _ in "original" }
        var original = MetadataRecorder()
        app.inspect(&original)

        app.register(AppKey.self, lifetime: .transient) { _ in "replacement" }
        var replacement = MetadataRecorder()
        app.inspect(&replacement)
        app.shutdown()
        var drained = MetadataRecorder()
        app.inspect(&drained)

        let previous = try #require(original.scopes.first?.registrations.first)
        #expect(previous.lifetime == .singleton)
        #expect(previous.hasShutdownHook)
        let current = try #require(replacement.scopes.first?.registrations.first)
        #expect(replacement.scopes.first?.registrations.count == 1)
        #expect(ObjectIdentifier(current.key) == ObjectIdentifier(AppKey.self))
        #expect(current.lifetime == .transient)
        #expect(!current.hasShutdownHook)
        #expect(drained.scopes.first?.registrations.isEmpty == true)
    }

    @Test
    func metadataStopsAtRepeatedScopeAndCallbacksCanReadStorage() {
        let root = CustomScope()
        let leaf: any Container = CustomScope(enclosing: root)
        root.register(AppKey.self) { _ in "root" }
        leaf.register(RequestKey.self) { _ in "leaf" }
        var visitor = StorageReadingVisitor(storages: [
            ObjectIdentifier(leaf): leaf.storage,
            ObjectIdentifier(root): root.storage,
        ])

        leaf.inspect(&visitor)

        #expect(visitor.keysByScope == [["RequestKey"], ["AppKey"]])
    }

    @Test
    func metadataAndReportDoNotBuildOrRetireServices() {
        let app = AppScope()
        let built = Mutex(0)
        let shutdowns = Mutex(0)
        let sentinel = "SERVICE_VALUE_SENTINEL"
        app.register(AppKey.self, onShutdown: { _ in shutdowns.withLock { $0 += 1 } }) { _ in
            built.withLock { $0 += 1 }
            return sentinel
        }
        app.register(RequestKey.self, lifetime: .transient) { _ in
            Issue.record("Inspection built a transient")
            return sentinel
        }
        app.register(LazyKey.self) { _ in
            Issue.record("Inspection built a lazy singleton")
            return sentinel
        }
        #expect(app.make(AppKey.self) == sentinel)

        var visitor = MetadataRecorder()
        app.inspect(&visitor)
        #expect(visitor.scopes.first?.registrations.count == 3)
        let text = app.inspectionDescription
        #expect(!text.contains(sentinel))
        #expect(built.withLock { $0 } == 1)
        #expect(shutdowns.withLock { $0 } == 0)
        app.shutdown()
        #expect(shutdowns.withLock { $0 } == 1)
    }

    @Test
    func reportSortsRegistrationsAndDescribesEmptyScopesWithoutAddresses() {
        let first = AppScope()
        first.register(RequestKey.self, lifetime: .transient) { _ in "first" }
        first.register(AppKey.self) { _ in "first" }
        let second = AppScope()
        second.register(AppKey.self) { _ in "second" }
        second.register(RequestKey.self, lifetime: .transient) { _ in "second" }

        let text = RequestScope(application: first).inspectionDescription
        #expect(text == RequestScope(application: second).inspectionDescription)
        #expect(
            text == """
                CascadeKit.RequestScope (depth 0): <empty>
                CascadeKit.AppScope (depth 1):
                  CascadeKitTests.ContainerVisitorTests.AppKey -> Swift.String [singleton, shutdown hook: no]
                  CascadeKitTests.ContainerVisitorTests.RequestKey -> Swift.String [transient, shutdown hook: no]
                """)
        #expect(!CustomScope().inspectionDescription.contains("unknown context"))
    }
}
