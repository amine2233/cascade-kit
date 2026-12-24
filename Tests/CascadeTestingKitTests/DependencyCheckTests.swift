import CascadeKit
import CascadeTestingKit
import Synchronization
import Testing

private enum OptionalKey: DependencyKey {
    static var liveValue: String? {
        Issue.record("Metadata check evaluated the fallback default")
        return nil
    }
}

private enum OtherOptionalKey: DependencyKey {
    static let liveValue: String? = nil
}

private enum MissingOptionalKey: DependencyKey {
    static let liveValue: String? = nil
}

private enum AppServiceKey: StorageKey {
    typealias Value = String
}

private class BaseServiceKey: StorageKey {
    typealias Value = String
}

private final class ChildServiceKey: BaseServiceKey {}

@Suite
struct DependencyCheckTests {
    @Test
    func registrationChecksUseTheGenericStorageKeyRatherThanTheDynamicMetatype() throws {
        let app = AppScope()
        let request = RequestScope(application: app)
        let key: BaseServiceKey.Type = ChildServiceKey.self
        let factoryCalls = Mutex(0)
        let shutdowns = Mutex<[String]>([])
        app.register(
            key, requires: [],
            onShutdown: { value in
                shutdowns.withLock { $0.append(value) }
            }
        ) { _ in
            factoryCalls.withLock { $0 += 1 }
            return "original"
        }

        let check = CascadeTesting.checkRegistrations([BaseServiceKey.self, key], in: request)
        let owner = try #require(check.requirements.first?.owner)
        #expect(owner.identity == ObjectIdentifier(app))
        #expect(owner.depth == 1)
        #expect(check.requirements.last?.owner == nil)
        #expect(check.diagnostics.count == 1)
        #expect(check.diagnostics.first?.contains("CascadeTestingKitTests.ChildServiceKey") == true)

        var requiredKeys = RequiredKeysVisitor(requiring: [BaseServiceKey.self, key])
        request.accept(&requiredKeys)
        #expect(
            requiredKeys.missingKeys.map(ObjectIdentifier.init) == [
                ObjectIdentifier(ChildServiceKey.self)
            ])
        var descriptions = ContainerDescriptionVisitor()
        request.accept(&descriptions)
        #expect(descriptions.description.contains(": BaseServiceKey"))
        #expect(!descriptions.description.contains("ChildServiceKey"))
        #expect(factoryCalls.withLock { $0 } == 0)
        #expect(shutdowns.withLock { $0.isEmpty })

        #expect(request.resolveIfRegistered(ChildServiceKey.self) == nil)
        #expect(request.resolveIfRegistered(BaseServiceKey.self) == "original")
        #expect(request.resolveIfRegistered(key) == "original")
        #expect(factoryCalls.withLock { $0 } == 1)
        app.register(
            BaseServiceKey.self, requires: [],
            onShutdown: { value in
                shutdowns.withLock { $0.append(value) }
            }
        ) { _ in "replacement" }
        #expect(shutdowns.withLock { $0 } == ["original"])
        #expect(request.resolveIfRegistered(key) == "replacement")
        request.shutdown()
        #expect(shutdowns.withLock { $0 } == ["original"])
        app.shutdown()
        #expect(shutdowns.withLock { $0 } == ["original", "replacement"])
    }

    @Test
    func registrationsReportNearestOwnerAndSearchedChain() throws {
        let app = AppScope()
        let request = RequestScope(application: app)
        app.register(OptionalKey.self) { _ in "app" }
        app.register(AppServiceKey.self) { _ in "app only" }
        request.register(OptionalKey.self) { _ in "request" }

        let check = CascadeTesting.checkRegistrations(
            [OptionalKey.self, AppServiceKey.self, OtherOptionalKey.self],
            in: request
        )
        let requestOwner = try #require(check.requirements[0].owner)
        #expect(requestOwner.identity == ObjectIdentifier(request))
        #expect(ObjectIdentifier(requestOwner.containerType) == ObjectIdentifier(RequestScope.self))
        #expect(requestOwner.depth == 0)
        let appOwner = try #require(check.requirements[1].owner)
        #expect(appOwner.identity == ObjectIdentifier(app))
        #expect(ObjectIdentifier(appOwner.containerType) == ObjectIdentifier(AppScope.self))
        #expect(appOwner.depth == 1)
        #expect(check.requirements[2].owner == nil)
        #expect(ObjectIdentifier(check.requirements[2].key) == ObjectIdentifier(OtherOptionalKey.self))
        #expect(
            check.searchedScopes.map(\.identity) == [ObjectIdentifier(request), ObjectIdentifier(app)])
        #expect(
            check.diagnostics == [
                "Missing factory registration for CascadeTestingKitTests.OtherOptionalKey. "
                    + "Searched CascadeKit.RequestScope (depth 0) -> CascadeKit.AppScope (depth 1). "
                    + "Register the key in one of these scopes."
            ])
    }

    @Test
    func overridesRequireTheExactExplicitKeyAndAcceptNil() {
        let app = AppScope()
        app.register(OptionalKey.self) { _ in "registered" }
        let unset = DependencyScope(DependencyValues())
        let registered = unset.derived { $0.container = app }
        let differentKey = unset.derived { $0[OtherOptionalKey.self] = nil }
        for scope in [unset, registered, differentKey] {
            let check = CascadeTesting.checkOverrides([OptionalKey.self], in: scope)
            #expect(check.missingKeys.map(ObjectIdentifier.init) == [ObjectIdentifier(OptionalKey.self)])
            #expect(
                check.diagnostics == [
                    "Missing explicit override for CascadeTestingKitTests.OptionalKey. "
                        + "Set it in withScope(overrides:) or an outer dependency scope."
                ])
        }

        let explicit = unset.derived { $0[OptionalKey.self] = nil }
        #expect(CascadeTesting.checkOverrides([OptionalKey.self], in: explicit).diagnostics.isEmpty)
        explicit.run {
            CascadeTesting.withScope {
                #expect(CascadeTesting.checkOverrides([OptionalKey.self]).diagnostics.isEmpty)
            }
        }
        let unregistered = AppScope()
        explicit.run {
            #expect(
                CascadeTesting.checkRegistrations([OptionalKey.self], in: unregistered).diagnostics.count
                    == 1)
        }
    }

    @Test
    func checksComposeInRequirementOrderWithoutResolvingOrTearingDown() throws {
        func setup(reversed: Bool) -> (AppScope, DependencyScope) {
            let app = AppScope()
            func registerLeaf() {
                app.register(
                    AppServiceKey.self, requires: [],
                    onShutdown: { _ in
                        Issue.record("Inspection shut down a resolved service")
                    }
                ) { _ in "SERVICE_VALUE_SENTINEL" }
            }
            func registerUnresolved() {
                app.register(OptionalKey.self, requires: [MissingOptionalKey.self]) { _ in
                    Issue.record("Inspection ran an unresolved factory")
                    return "UNRESOLVED_VALUE_SENTINEL"
                }
            }
            if reversed {
                registerUnresolved()
                registerLeaf()
            } else {
                registerLeaf()
                registerUnresolved()
            }
            #expect(app.make(AppServiceKey.self) == "SERVICE_VALUE_SENTINEL")
            let scope = DependencyScope(DependencyValues()).derived {
                $0.container = app
                if reversed {
                    $0[OtherOptionalKey.self] = "OVERRIDE_VALUE_SENTINEL"
                    $0[MissingOptionalKey.self] = nil
                } else {
                    $0[MissingOptionalKey.self] = nil
                    $0[OtherOptionalKey.self] = "OVERRIDE_VALUE_SENTINEL"
                }
            }
            return (app, scope)
        }

        let reports = try [false, true].map { reversed in
            let (app, scope) = setup(reversed: reversed)
            let requirements: [any DependencyKey.Type] = [
                MissingOptionalKey.self, OtherOptionalKey.self, OptionalKey.self,
            ]
            let registrations = CascadeTesting.checkRegistrations(requirements, in: app)
            let overrides = CascadeTesting.checkOverrides(requirements, in: scope)
            let findings = app.declaredDependencyGraph().validate().diagnostics
            try #require(findings.count == 1)
            if case .missingRegistration(let source, let key) = findings[0] {
                #expect(source.owner == ObjectIdentifier(app))
                #expect(source.key == ObjectIdentifier(OptionalKey.self))
                #expect(ObjectIdentifier(key) == ObjectIdentifier(MissingOptionalKey.self))
            } else {
                Issue.record("Expected a missing declared registration")
            }
            #expect(app.resolveIfRegistered(AppServiceKey.self) == "SERVICE_VALUE_SENTINEL")
            return registrations.diagnostics + overrides.diagnostics
        }
        #expect(reports[0] == reports[1])
        #expect(
            reports[0] == [
                "Missing factory registration for CascadeTestingKitTests.MissingOptionalKey. "
                    + "Searched CascadeKit.AppScope (depth 0). Register the key in one of these scopes.",
                "Missing factory registration for CascadeTestingKitTests.OtherOptionalKey. "
                    + "Searched CascadeKit.AppScope (depth 0). Register the key in one of these scopes.",
                "Missing explicit override for CascadeTestingKitTests.OptionalKey. "
                    + "Set it in withScope(overrides:) or an outer dependency scope.",
            ])
    }
}
