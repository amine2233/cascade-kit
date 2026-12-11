import CascadeKit
import Testing

private enum NameKey: DependencyKey {
    static let liveValue = "live"
    static let testValue = "test"
    static let previewValue = "preview"
}

private final class Reference: Sendable {
    let marker: String

    init(_ marker: String) {
        self.marker = marker
    }
}

private enum ReferenceKey: DependencyKey {
    static var liveValue: Reference {
        Reference("live")
    }

    static var testValue: Reference {
        Reference("test")
    }

    static var previewValue: Reference {
        Reference("preview")
    }
}

extension DependencyValues {
    fileprivate var scopeTestName: String {
        get { self[NameKey.self] }
        set { self[NameKey.self] = newValue }
    }

    fileprivate var scopeTestReference: Reference {
        get { self[ReferenceKey.self] }
        set { self[ReferenceKey.self] = newValue }
    }
}

private struct Consumer {
    @Dependency(\.scopeTestName) var name
    @Dependency(\.scopeTestReference) var reference
}

private enum Failure: Error, Equatable {
    case expected
}

private actor Rendezvous {
    private var first: CheckedContinuation<Void, Never>?

    func arrive() async {
        if let first {
            self.first = nil
            first.resume()
        } else {
            await withCheckedContinuation { first = $0 }
        }
    }
}

private actor ScopeReader {
    func read() -> String {
        Consumer().name
    }
}

private final class LocalResult {
    var name = ""
}

private struct DelayedService: Sendable {
    @Dependency(\.scopeTestName) var name

    func actions() -> AsyncStream<String> {
        AsyncStream { continuation in
            continuation.yield(name)
            continuation.finish()
        }
    }
}

@Suite
struct DependencyScopeTests {
    @Test
    func captureAndDeriveAfterDynamicBinding() throws {
        let consumer = Consumer()
        let captured = withDependencies {
            $0.scopeTestName = "captured"
        } operation: {
            DependencyScope.current
        }
        let child = captured.derived { $0.scopeTestName = "child" }

        #expect(consumer.name == "live")
        #expect(captured.run { consumer.name } == "captured")
        withDependencies {
            $0.scopeTestName = "caller"
        } operation: {
            #expect(child.run { consumer.name } == "child")
            #expect(consumer.name == "caller")
        }
        #expect(captured.run { consumer.name } == "captured")
        #expect(consumer.name == "live")

        var explicit = DependencyValues()
        explicit.scopeTestName = "explicit"
        let initialized = DependencyScope(explicit)
        explicit.scopeTestName = "changed"
        #expect(initialized.run { consumer.name } == "explicit")
        #expect(DependencyScope.capture { $0.scopeTestName = "direct" }.run {
            consumer.name
        } == "direct")

        #expect(throws: Failure.expected) {
            try captured.run {
                #expect(consumer.name == "captured")
                throw Failure.expected
            }
        }
        #expect(consumer.name == "live")
    }

    @Test
    @MainActor
    func asyncActorIsolationAndErrors() async {
        let scope = DependencyScope.capture { $0.scopeTestName = "actor" }
        let result = await scope.run {
            let value = LocalResult()
            value.name = Consumer().name
            await Task.yield()
            #expect(Consumer().name == "actor")
            MainActor.preconditionIsolated()
            return value
        }
        #expect(result.name == "actor")
        let syncResult = scope.run {
            let value = LocalResult()
            MainActor.preconditionIsolated()
            value.name = Consumer().name
            return value
        }
        #expect(syncResult.name == "actor")

        do {
            try await scope.run {
                await Task.yield()
                #expect(Consumer().name == "actor")
                throw Failure.expected
            }
            Issue.record("Expected scoped operation to throw")
        } catch {
            #expect(error as? Failure == .expected)
        }
        #expect(Consumer().name == "live")
    }

    @Test
    func restoresAfterCancellation() async {
        let scope = DependencyScope.capture { $0.scopeTestName = "cancelled" }
        let (stream, continuation) = AsyncStream<Void>.makeStream()
        let (waitingStream, waitingContinuation) = AsyncStream<Void>.makeStream()
        let task = Task {
            do {
                try await scope.run {
                    #expect(Consumer().name == "cancelled")
                    continuation.yield()
                    var waiter = waitingStream.makeAsyncIterator()
                    _ = await waiter.next()
                    try Task.checkCancellation()
                }
                Issue.record("Expected cancellation")
            } catch {
                #expect(error is CancellationError)
            }
            return Consumer().name
        }
        var iterator = stream.makeAsyncIterator()
        _ = await iterator.next()
        task.cancel()
        #expect(await task.value == "live")
        continuation.finish()
        waitingContinuation.finish()
    }

    @Test
    func concurrentScopesAndTaskPropagation() async {
        let rendezvous = Rendezvous()
        let first = DependencyScope.capture { $0.scopeTestName = "first" }
        let second = DependencyScope.capture { $0.scopeTestName = "second" }
        async let a = first.run {
            await rendezvous.arrive()
            return Consumer().name
        }
        async let b = second.run {
            await rendezvous.arrive()
            return Consumer().name
        }
        let pair = await (a, b)
        #expect(pair.0 == "first")
        #expect(pair.1 == "second")

        let reader = ScopeReader()
        await first.run {
            #expect(await reader.read() == "first")
            async let child = reader.read()
            #expect(await child == "first")
            #expect(await Task { Consumer().name }.value == "first")
            #expect(await Task.detached { Consumer().name }.value == "live")
            #expect(await Task.detached { first.run { Consumer().name } }.value == "first")
        }
        #expect(Consumer().name == "live")
    }

    @Test
    func isolatedCachesAndReferenceIdentity() {
        let preview = DependencyScope.isolatedPreview()
        let otherPreview = DependencyScope.isolatedPreview()
        let a = preview.run { Consumer().reference }
        #expect(a.marker == "preview")
        #expect(preview.run { Consumer().reference } === a)
        #expect(preview.derived { _ in }.run { Consumer().reference } === a)
        #expect(otherPreview.run { Consumer().reference } !== a)

        let test = DependencyScope.isolatedTest()
        let otherTest = DependencyScope.isolatedTest()
        let b = test.run { Consumer().reference }
        #expect(b.marker == "test")
        #expect(test.run { Consumer().reference } === b)
        #expect(test.derived { _ in }.run { Consumer().reference } === b)
        #expect(otherTest.run { Consumer().reference } !== b)

        let changedContext = preview.derived { $0.context = .live }
        let live = changedContext.run { Consumer().reference }
        #expect(changedContext.run { Consumer().reference } === live)
        #expect(live !== Consumer().reference)

        let override = Reference("override")
        let inherited = withDependencies {
            $0.scopeTestReference = override
        } operation: {
            DependencyScope.isolatedPreview()
        }
        #expect(inherited.run { Consumer().reference } === override)
        #expect(inherited.derived { _ in }.run { Consumer().reference } === override)

        let legacy = preview.run {
            withTestDependencies { DependencyScope.current }
        }
        #expect(legacy.run { Consumer().reference }.marker == "test")
        let legacyLive = legacy.derived { $0.context = .live }
        #expect(legacyLive.run { Consumer().reference } === Consumer().reference)
    }

    @Test
    func containerPrecedenceAndOptIn() {
        let app = AppScope()
        app.register(NameKey.self) { _ in "registered" }
        let (captured, preview, test) = withDependencies {
            $0.container = app
        } operation: {
            (DependencyScope.current, DependencyScope.isolatedPreview(), DependencyScope.isolatedTest())
        }
        #expect(captured.run { Consumer().name } == "registered")
        #expect(captured.derived { _ in }.run { Consumer().name } == "registered")
        #expect(preview.run { Consumer().name } == "preview")
        #expect(test.run { Consumer().name } == "test")
        let optedIn = preview.derived { $0.container = app }
        #expect(optedIn.run { Consumer().name } == "registered")
        #expect(optedIn.derived { $0.scopeTestName = "explicit" }.run {
            Consumer().name
        } == "explicit")
        let direct = DependencyScope.isolatedTest { $0.container = app }
        #expect(direct.run { Consumer().name } == "registered")
        #expect(app.make(NameKey.self) == "registered")
    }

    @Test
    func delayedServiceUsesCapturedBinding() async {
        let (scope, service) = withDependencies {
            $0.scopeTestName = "delayed"
        } operation: {
            (DependencyScope.current, DelayedService())
        }
        #expect(service.name == "live")
        let action = await scope.run {
            var iterator = service.actions().makeAsyncIterator()
            return await iterator.next()
        }
        #expect(action == "delayed")
        #expect(service.name == "live")
    }
}
