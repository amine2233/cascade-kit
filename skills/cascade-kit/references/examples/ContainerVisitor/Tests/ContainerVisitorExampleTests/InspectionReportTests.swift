import CascadeKit
import Foundation
import Synchronization
import Testing

@testable import container_visitor

private enum SharedKey: StorageKey { typealias Value = String }
private enum CountKey: StorageKey { typealias Value = Int }
private enum LabelKey: DependencyKey {
    static var liveValue: String? {
        Issue.record("Reporting accessed a dependency default")
        return nil
    }
}

@Test func shadowedRegistrationsAreReportedLocally() throws {
    let app = AppScope()
    app.register(SharedKey.self, onShutdown: { _ in }) { _ in "app" }
    let request = RequestScope(application: app)
    request.register(SharedKey.self, lifetime: .transient) { _ in "request" }
    let scope = DependencyScope(DependencyValues())
    let report = InspectionReport(container: request, captured: scope, derived: scope)

    #expect(report.containers.map(\.depth) == [0, 1])
    let child = try #require(report.containers.first)
    let parent = try #require(report.containers.last)
    #expect(child.total == 1)
    #expect(child.singleton == 0)
    #expect(child.transient == 1)
    #expect(parent.total == 1)
    #expect(parent.singleton == 1)
    #expect(parent.transient == 0)
    #expect(child.registrations.count == 1)
    #expect(parent.registrations.count == 1)
    let childRegistration = try #require(child.registrations.first)
    let parentRegistration = try #require(parent.registrations.first)
    #expect(childRegistration.key.hasSuffix(".SharedKey"))
    #expect(childRegistration.key == parentRegistration.key)
    #expect(childRegistration.service == "Swift.String")
    #expect(parentRegistration.service == "Swift.String")
    #expect(childRegistration.lifetime == "transient")
    #expect(parentRegistration.lifetime == "singleton")
    #expect(!childRegistration.hasShutdownHook)
    #expect(parentRegistration.hasShutdownHook)
    #expect(report.text.contains("[transient, shutdown hook: no]"))
    #expect(report.text.contains("[singleton, shutdown hook: yes]"))
}

@Test func emptyContainerAndUnboundScopeAreExplicit() throws {
    let app = AppScope()
    app.register(SharedKey.self) { _ in "app" }
    let request = RequestScope(application: app)
    let scope = DependencyScope(DependencyValues())
    let report = InspectionReport(container: request, captured: scope, derived: scope)

    let json = try #require(
        JSONSerialization.jsonObject(with: Data(report.json().utf8)) as? [String: Any])
    let containers = try #require(json["containers"] as? [[String: Any]])
    #expect(containers.map { $0["depth"] as? Int } == [0, 1])
    let child = try #require(containers.first)
    #expect(child["type"] as? String == "CascadeKit.RequestScope")
    #expect(["total", "singleton", "transient"].map { child[$0] as? Int } == [0, 0, 0])
    #expect((child["registrations"] as? [[String: Any]])?.isEmpty == true)
    let captured = try #require(json["captured"] as? [String: Any])
    #expect(captured["container"] is NSNull)
    #expect(captured["explicitOverrides"] as? [String] == [])
    #expect(
        report.text.hasPrefix(
            "CascadeKit.RequestScope (depth 0): local registrations = 0 (singleton: 0, transient: 0)\n  <empty>"
        ))
    #expect(report.text.contains("Container: <unbound>\n  Explicit overrides: <empty>"))
}

@Test func equivalentReportsHaveIdenticalJSONAcrossInsertionOrders() throws {
    func fixture(reversed: Bool) -> (request: RequestScope, report: InspectionReport) {
        let app = AppScope()
        let register: [(AppScope) -> Void] = [
            { $0.register(SharedKey.self) { _ in "app" } },
            { $0.register(CountKey.self, lifetime: .transient) { _ in 1 } },
            { app in
                enum CollidingKey: StorageKey { typealias Value = String }
                app.register(CollidingKey.self, onShutdown: { _ in }) { _ in "configured" }
            },
            { app in
                enum CollidingKey: StorageKey { typealias Value = String }
                app.register(CollidingKey.self) { _ in "no hook" }
            },
        ]
        for addRegistration in reversed ? Array(register.reversed()) : register {
            addRegistration(app)
        }

        let request = RequestScope(application: app)
        var values = DependencyValues()
        values.container = request
        let override: [(inout DependencyValues) -> Void] = [
            { $0[TraceEnabledKey.self] = true },
            { $0[LabelKey.self] = nil },
        ]
        for addOverride in reversed ? Array(override.reversed()) : override {
            addOverride(&values)
        }
        let captured = DependencyScope(values)
        let derived = captured.derived {
            $0.context = .test
            $0.container = app
        }
        return (request, InspectionReport(container: request, captured: captured, derived: derived))
    }

    let (forwardRequest, forward) = fixture(reversed: false)
    let (reverseRequest, reverse) = fixture(reversed: true)
    #expect(forwardRequest !== reverseRequest)
    let forwardJSON = try forward.json()
    let reverseJSON = try reverse.json()
    #expect(Data(forwardJSON.utf8) == Data(reverseJSON.utf8))
    for output in [forwardJSON, forward.text] {
        #expect(!output.contains("ObjectIdentifier"))
        #expect(!output.contains("unknown context"))
    }
    let parent = try #require(forward.containers.last)
    let collisions = parent.registrations.filter { $0.key.hasSuffix(".CollidingKey") }
    #expect(collisions.count == 2)
    #expect(Set(collisions.map(\.key)).count == 1)
    #expect(collisions.map(\.hasShutdownHook) == [false, true])
    #expect(forward.captured.explicitOverrides.count == 2)
    #expect(forward.captured.explicitOverrides == forward.derived.explicitOverrides)
    #expect(forward.captured.explicitOverrides.contains { $0.hasSuffix(".LabelKey") })
}

@Test func reportOmitsValuesWithoutInvokingCallbacks() throws {
    let callbackCount = Mutex(0)
    let app = AppScope()
    app.register(SharedKey.self) { _ in
        callbackCount.withLock { $0 += 1 }
        return "registered service"
    }
    app.register(
        CountKey.self,
        onShutdown: { _ in
            callbackCount.withLock { $0 += 1 }
        }
    ) { _ in 1 }
    _ = app.make(CountKey.self)
    let distinctiveValue = "private-override-value-not-for-export"
    var values = DependencyValues()
    values.container = app
    values[LabelKey.self] = distinctiveValue
    let scope = DependencyScope(values)
    let report = InspectionReport(container: app, captured: scope, derived: scope)

    let json = try report.json()
    for output in [json, report.text] {
        #expect(!output.contains(distinctiveValue))
        #expect(!output.contains("registered service"))
        #expect(output.contains(".LabelKey"))
    }
    #expect(callbackCount.withLock { $0 } == 0)
}
