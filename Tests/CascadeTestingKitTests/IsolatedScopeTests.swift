import CascadeKit
import CascadeTestingKit
import Synchronization
import Testing

private enum NameKey: DependencyKey {
    static let liveValue = "live"
    static let testValue = "test"
    static let previewValue = "preview"
}

private enum LocaleKey: DependencyKey {
    static let liveValue = "en"
}

private final class Service: Sendable {}

private enum ServiceKey: DependencyKey {
    static var liveValue: Service { Service() }
    static var testValue: Service { Service() }
}

private final class ExpectedFailure: Error {}

private final class LocalResult {
    var name = ""
}

@MainActor
private final class ActorState {
    let result = LocalResult()
    var completed = false
}

private actor Rendezvous {
    private var waiting: CheckedContinuation<Void, Never>?

    func arrive() async {
        if let waiting {
            self.waiting = nil
            waiting.resume()
        } else {
            await withCheckedContinuation { waiting = $0 }
        }
    }
}

@Suite
struct IsolatedScopeTests {
    @Test
    func synchronousResultsAndErrorsRestoreBindings() {
        let app = AppScope()
        let inheritedService = Service()
        let failure = ExpectedFailure()
        withDependencies {
            $0.container = app
            $0.context = .preview
            $0[NameKey.self] = "outer"
            $0[ServiceKey.self] = inheritedService
        } operation: {
            let result = CascadeTesting.withScope(overrides: { $0[NameKey.self] = "inner" }) {
                #expect(DependencyValues.current[ServiceKey.self] === inheritedService)
                #expect(DependencyScope.current.metadata.context == .test)
                return DependencyValues.current[NameKey.self]
            }
            #expect(result == "inner")
            #expect(DependencyValues.current[NameKey.self] == "outer")
            #expect(DependencyScope.current.metadata.containerIdentity == ObjectIdentifier(app))
            #expect(DependencyScope.current.metadata.context == .preview)

            do {
                try CascadeTesting.withScope(overrides: { $0[NameKey.self] = "throwing" }) {
                    #expect(DependencyValues.current[NameKey.self] == "throwing")
                    throw failure
                }
                Issue.record("Expected the operation to throw")
            } catch {
                #expect((error as? ExpectedFailure) === failure)
            }
            #expect(DependencyValues.current[NameKey.self] == "outer")
            #expect(DependencyScope.current.metadata.containerIdentity == ObjectIdentifier(app))
            #expect(DependencyScope.current.metadata.context == .preview)
        }
    }

    @Test
    @MainActor
    func asynchronousResultsAndErrorsStayOnCallerActorAndRestoreBindings() async {
        let app = AppScope()
        let state = ActorState()
        let failure = ExpectedFailure()
        let outer = DependencyScope.capture {
            $0.container = app
            $0[NameKey.self] = "outer"
        }
        await outer.run {
            let result = await CascadeTesting.withScope(overrides: { $0[NameKey.self] = "inner" }) {
                await Task.yield()
                MainActor.preconditionIsolated()
                state.result.name = DependencyValues.current[NameKey.self]
                state.completed = true
                return state.result
            }
            #expect(result === state.result)
            #expect(result.name == "inner")
            #expect(state.completed)
            #expect(DependencyValues.current[NameKey.self] == "outer")
            #expect(DependencyScope.current.metadata.containerIdentity == ObjectIdentifier(app))

            do {
                try await CascadeTesting.withScope {
                    await Task.yield()
                    MainActor.preconditionIsolated()
                    #expect(DependencyValues.current[NameKey.self] == "outer")
                    #expect(DependencyScope.current.metadata.containerIdentity == nil)
                    throw failure
                }
                Issue.record("Expected the operation to throw")
            } catch {
                #expect((error as? ExpectedFailure) === failure)
            }
            #expect(DependencyValues.current[NameKey.self] == "outer")
            #expect(DependencyScope.current.metadata.containerIdentity == ObjectIdentifier(app))
        }
    }

    @Test
    func concurrentInvocationsKeepOverridesAndFallbackCachesSeparate() async {
        let rendezvous = Rendezvous()
        func readService(withName name: String) async -> Service {
            await CascadeTesting.withScope(overrides: { $0[NameKey.self] = name }) {
                let service = DependencyValues.current[ServiceKey.self]
                #expect(DependencyValues.current[NameKey.self] == name)
                await rendezvous.arrive()
                #expect(DependencyValues.current[NameKey.self] == name)
                #expect(DependencyValues.current[ServiceKey.self] === service)
                return service
            }
        }

        async let first = readService(withName: "first")
        async let second = readService(withName: "second")
        let (firstService, secondService) = await (first, second)
        #expect(firstService !== secondService)
    }

    @Test
    func containersRequireOptInAndPreserveLookupPrecedence() {
        let app = AppScope()
        let request = RequestScope(application: app)
        app.register(NameKey.self) { _ in "app" }
        app.register(LocaleKey.self) { _ in "it" }
        request.register(NameKey.self) { _ in "request" }

        withDependencies {
            $0.container = app
        } operation: {
            #expect(CascadeTesting.withScope { DependencyValues.current[NameKey.self] } == "test")
            #expect(
                CascadeTesting.withScope(container: app) { DependencyValues.current[NameKey.self] } == "app"
            )
            CascadeTesting.withScope(container: request) {
                #expect(DependencyValues.current[NameKey.self] == "request")
                #expect(DependencyValues.current[LocaleKey.self] == "it")
            }
            CascadeTesting.withScope(container: request, overrides: { $0[NameKey.self] = "override" }) {
                #expect(DependencyValues.current[NameKey.self] == "override")
            }
            #expect(DependencyValues.current[NameKey.self] == "app")
        }
    }

    @Test(arguments: [false, true])
    func callerOwnedContainersRemainUsable(throwsError: Bool) {
        let app = AppScope()
        let request = RequestScope(application: app)
        let shutdowns = Mutex(0)
        let onShutdown: @Sendable (Service) -> Void = { _ in
            shutdowns.withLock { $0 += 1 }
        }
        app.register(ServiceKey.self, onShutdown: onShutdown) { _ in Service() }
        request.register(ServiceKey.self, onShutdown: onShutdown) { _ in Service() }
        let appService = app.make(ServiceKey.self)
        let requestService = request.make(ServiceKey.self)
        let failure = ExpectedFailure()

        let bindings: [(any Container, Service)] = [(app, appService), (request, requestService)]
        for (container, service) in bindings {
            do {
                try CascadeTesting.withScope(container: container) {
                    #expect(DependencyValues.current[ServiceKey.self] === service)
                    if throwsError { throw failure }
                }
                #expect(!throwsError)
            } catch {
                #expect(throwsError)
                #expect((error as? ExpectedFailure) === failure)
            }
            #expect(shutdowns.withLock { $0 } == 0)
            #expect(app.resolveIfRegistered(ServiceKey.self) === appService)
            #expect(request.resolveIfRegistered(ServiceKey.self) === requestService)
        }

        request.shutdown()
        app.shutdown()
        #expect(shutdowns.withLock { $0 } == 2)
    }
}
