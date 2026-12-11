import Dispatch
import Synchronization
import Testing
@testable import CascadeKit

private final class ResolutionService: Sendable {}

private enum ResolutionServiceKey: StorageKey {
    typealias Value = ResolutionService
}

private enum OtherResolutionServiceKey: StorageKey {
    typealias Value = ResolutionService
}

private final class ResolutionCounter: Sendable {
    private let state = Mutex(0)

    var count: Int {
        state.withLock { $0 }
    }

    var isEmpty: Bool {
        count == 0
    }

    func increment() {
        state.withLock { $0 += 1 }
    }
}

/// Keeps the first factory in flight while a second caller starts resolving.
private final class BuildControl: Sendable {
    let started = DispatchSemaphore(value: 0)
    let release = DispatchGroup()
    let builds = ResolutionCounter()

    init() {
        release.enter()
    }

    func build() -> ResolutionService {
        builds.increment()
        started.signal()
        release.wait()
        return ResolutionService()
    }
}

private final class ResolutionResults: Sendable {
    private let values = Mutex<[ResolutionService]>([])

    func append(_ value: ResolutionService) {
        values.withLock { $0.append(value) }
    }

    var all: [ResolutionService] {
        values.withLock { $0 }
    }
}

private enum ContendedDefaultKey: DependencyKey {
    static let control = BuildControl()
    static var liveValue: ResolutionService {
        control.build()
    }
}

private final class ResolutionRendezvous: Sendable {
    private let first = DispatchSemaphore(value: 0)
    private let second = DispatchSemaphore(value: 0)

    func enterFirst() {
        first.signal()
        second.wait()
    }

    func enterSecond() {
        second.signal()
        first.wait()
    }
}

private enum CrossContainerDefaultKey: DependencyKey {
    static let rendezvous = ResolutionRendezvous()

    static var liveValue: ResolutionService {
        rendezvous.enterFirst()
        guard let container = DependencyValues.current.container else {
            fatalError("The test must bind a container.")
        }

        return container.make(ResolutionServiceKey.self)
    }
}

private enum RecursiveBareTestKey: DependencyKey {
    static let liveValue = 1
    static var testValue: Int {
        DependencyValues.current[RecursiveBareTestKey.self]
    }
}

private enum OptionalResolutionKey: DependencyKey {
    static let liveValue: Int? = 42
}

@Suite
struct ConcurrentResolutionTests {
    @Test
    func contendedSingletonPublishesExactlyOnce() {
        let app = AppScope()
        let control = BuildControl()
        app.register(ResolutionServiceKey.self) { _ in control.build() }
        checkContendedBuild(control) { app.make(ResolutionServiceKey.self) }
    }

    @Test
    func contendedDefaultPublishesExactlyOnce() {
        checkContendedBuild(ContendedDefaultKey.control) {
            DependencyValues.current[ContendedDefaultKey.self]
        }
    }

    private func checkContendedBuild(
        _ control: BuildControl,
        resolve: @escaping @Sendable () -> ResolutionService
    ) {
        let queue = DispatchQueue(label: "CascadeKit.contended-build", attributes: .concurrent)
        let workers = DispatchGroup()
        let results = ResolutionResults()
        let contenderStarted = DispatchSemaphore(value: 0)

        queue.async(group: workers) {
            results.append(resolve())
        }
        let firstStarted = control.started.wait(timeout: .now() + .seconds(10))

        queue.async(group: workers) {
            contenderStarted.signal()
            results.append(resolve())
        }
        let secondStarted = contenderStarted.wait(timeout: .now() + .seconds(10))
        control.release.leave()

        #expect(firstStarted == .success)
        #expect(secondStarted == .success)
        #expect(workers.wait(timeout: .now() + .seconds(10)) == .success)
        #expect(control.builds.count == 1)
        let values = results.all
        #expect(values.count == 2)
        if values.count == 2 {
            #expect(values[0] === values[1])
        }
    }

    @Test
    func concurrentAcyclicFactoriesCanBuildIndependently() {
        let app = AppScope()
        let rendezvous = ResolutionRendezvous()
        app.register(ResolutionServiceKey.self) { _ in
            rendezvous.enterFirst()
            return ResolutionService()
        }
        app.register(OtherResolutionServiceKey.self) { container in
            rendezvous.enterSecond()
            return container.make(ResolutionServiceKey.self)
        }

        let queue = DispatchQueue(label: "CascadeKit.acyclic", attributes: .concurrent)
        let workers = DispatchGroup()
        let results = ResolutionResults()
        queue.async(group: workers) {
            results.append(app.make(ResolutionServiceKey.self))
        }
        queue.async(group: workers) {
            results.append(app.make(OtherResolutionServiceKey.self))
        }

        #expect(workers.wait(timeout: .now() + .seconds(10)) == .success)
        let values = results.all
        #expect(values.count == 2)
        if values.count == 2 {
            #expect(values[0] === values[1])
        }
    }

    @Test
    func crossThreadSingletonCycleTraps() async {
        await #expect(processExitsWith: .failure) {
            let app = AppScope()
            let rendezvous = ResolutionRendezvous()
            app.register(ResolutionServiceKey.self) { container in
                rendezvous.enterFirst()
                return container.make(OtherResolutionServiceKey.self)
            }
            app.register(OtherResolutionServiceKey.self) { container in
                rendezvous.enterSecond()
                return container.make(ResolutionServiceKey.self)
            }
            runConcurrentCycle {
                _ = app.make(ResolutionServiceKey.self)
            } second: {
                _ = app.make(OtherResolutionServiceKey.self)
            }
        }
    }

    @Test
    func crossThreadDefaultAndContainerCycleTraps() async {
        await #expect(processExitsWith: .failure) {
            let app = AppScope()
            app.register(ResolutionServiceKey.self) { _ in
                CrossContainerDefaultKey.rendezvous.enterSecond()
                return DependencyValues.current[CrossContainerDefaultKey.self]
            }
            runConcurrentCycle {
                withDependencies { $0.container = app } operation: {
                    _ = DependencyValues.current[CrossContainerDefaultKey.self]
                }
            } second: {
                _ = app.make(ResolutionServiceKey.self)
            }
        }
    }

    @Test
    func bareTestDefaultCycleTraps() async {
        await #expect(processExitsWith: .failure) {
            withDependencies { $0.context = .test } operation: {
                _ = DependencyValues.current[RecursiveBareTestKey.self]
            }
        }
    }

    @Test
    func replacingInitializedSingletonRunsOnlyItsHook() {
        let app = AppScope()
        let oldHook = ResolutionCounter()
        let newHook = ResolutionCounter()

        app.register(ResolutionServiceKey.self, onShutdown: { _ in
            oldHook.increment()
            // The old hook may access storage because no storage lock is held.
            _ = app.storage.contains(OtherResolutionServiceKey.self)
        }) { _ in ResolutionService() }
        let original = app.make(ResolutionServiceKey.self)

        app.register(ResolutionServiceKey.self, onShutdown: { _ in
            newHook.increment()
        }) { _ in ResolutionService() }
        #expect(oldHook.count == 1)
        #expect(newHook.isEmpty)
        let replacement = app.make(ResolutionServiceKey.self)
        #expect(replacement !== original)
        #expect(replacement === app.make(ResolutionServiceKey.self))

        app.shutdown()
        app.shutdown()
        #expect(oldHook.count == 1)
        #expect(newHook.count == 1)
    }

    @Test
    func replacementOfUnusedAndTransientRegistrationsDoesNotRunHooks() {
        let app = AppScope()
        let hook = ResolutionCounter()
        app.register(ResolutionServiceKey.self, onShutdown: { _ in hook.increment() }) { _ in
            ResolutionService()
        }
        app.register(
            ResolutionServiceKey.self,
            lifetime: .transient,
            onShutdown: { _ in hook.increment() }
        ) { _ in ResolutionService() }
        let first = app.make(ResolutionServiceKey.self)
        let second = app.make(ResolutionServiceKey.self)
        #expect(first !== second)

        app.register(ResolutionServiceKey.self) { _ in ResolutionService() }
        app.shutdown()
        #expect(hook.isEmpty)
    }

    @Test
    func requestShutdownDrainsItsOwnServicesOnly() {
        let app = AppScope()
        let request = RequestScope(application: app)
        let appHook = ResolutionCounter()
        let requestHook = ResolutionCounter()
        let storedHook = ResolutionCounter()

        app.register(ResolutionServiceKey.self, onShutdown: { _ in appHook.increment() }) { _ in
            ResolutionService()
        }
        request.register(ResolutionServiceKey.self, onShutdown: { _ in requestHook.increment() }) { _ in
            ResolutionService()
        }
        request.storage.set(OtherResolutionServiceKey.self, to: ResolutionService()) { _ in
            storedHook.increment()
        }
        let appService = app.make(ResolutionServiceKey.self)
        #expect(request.make(ResolutionServiceKey.self) !== appService)

        request.shutdown()
        request.shutdown()
        #expect(requestHook.count == 1)
        #expect(storedHook.count == 1)
        #expect(appHook.isEmpty)
        #expect(request.make(ResolutionServiceKey.self) === appService)

        app.shutdown()
        #expect(appHook.count == 1)
        #expect(app.resolveIfRegistered(ResolutionServiceKey.self) == nil)
    }

    @Test
    func cachedOptionalNilIsARegisteredValue() {
        let app = AppScope()
        let builds = ResolutionCounter()
        app.register(OptionalResolutionKey.self) { _ in
            builds.increment()
            return nil
        }
        withDependencies { $0.container = app } operation: {
            #expect(DependencyValues.current[OptionalResolutionKey.self] == nil)
            #expect(DependencyValues.current[OptionalResolutionKey.self] == nil)
        }
        let buildCount = builds.count
        #expect(buildCount == 1)
        let direct: Int?? = app.resolveIfRegistered(OptionalResolutionKey.self)
        #expect(direct == Optional<Int?>.some(nil))
        // An absent optional override must still reach the default.
        let values = DependencyValues()
        #expect(values[OptionalResolutionKey.self] == 42)
        var overridden = values
        overridden[OptionalResolutionKey.self] = nil
        #expect(overridden[OptionalResolutionKey.self] == nil)
    }
}

/// The timeout is a watchdog, not the synchronization mechanism: if a
/// regression deadlocks, the subprocess returns successfully and the expected
/// failure assertion fails instead of hanging for the whole test suite.
private func runConcurrentCycle(
    _ first: @escaping @Sendable () -> Void,
    second: @escaping @Sendable () -> Void
) {
    let queue = DispatchQueue(label: "CascadeKit.cyclic", attributes: .concurrent)
    let workers = DispatchGroup()
    queue.async(group: workers, execute: first)
    queue.async(group: workers, execute: second)
    _ = workers.wait(timeout: .now() + .seconds(10))
}
