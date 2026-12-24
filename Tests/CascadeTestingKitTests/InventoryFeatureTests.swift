import CascadeKit
import CascadeTestingKit
import Testing

private struct StockItem: Sendable {
    let name: String
    let count: Int
}

private protocol InventoryService: Sendable {
    func stock() async throws -> [StockItem]
}

private struct InventoryServiceMock: InventoryService {
    let items: [StockItem]

    func stock() async throws -> [StockItem] { items }
}

private enum InventoryServiceKey: DependencyKey {
    static var liveValue: any InventoryService {
        preconditionFailure("Register the app's inventory service or supply a test double.")
    }
}

extension DependencyValues {
    fileprivate var inventoryService: any InventoryService {
        get { self[InventoryServiceKey.self] }
        set { self[InventoryServiceKey.self] = newValue }
    }
}

private struct InventoryFeature {
    @Dependency(\.inventoryService) private var inventoryService

    func reorderList() async throws -> [String] {
        try await inventoryService.stock()
            .filter { $0.count < 3 }
            .map(\.name)
            .sorted()
    }
}

@Suite
struct InventoryFeatureTests {
    @Test
    func showsLowStockFromTheTestService() async throws {
        let app = AppScope()
        app.register(InventoryServiceKey.self, requires: []) { _ in
            Issue.record("The feature unexpectedly used the app registration")
            return InventoryServiceMock(items: [])
        }
        let registrations = CascadeTesting.checkRegistrations([InventoryServiceKey.self], in: app)
        try #require(
            registrations.diagnostics.isEmpty, "\(registrations.diagnostics.joined(separator: "\n"))")
        let graphDiagnostics = app.declaredDependencyGraph().validate().diagnostics
        #expect(graphDiagnostics.isEmpty)

        let stock = [
            StockItem(name: "Markers", count: 2),
            StockItem(name: "Paper", count: 8),
            StockItem(name: "Folders", count: 0),
        ]
        let reorderList = try await CascadeTesting.withScope(
            container: app,
            overrides: { $0.inventoryService = InventoryServiceMock(items: stock) }
        ) {
            let overrides = CascadeTesting.checkOverrides([InventoryServiceKey.self])
            try #require(
                overrides.diagnostics.isEmpty, "\(overrides.diagnostics.joined(separator: "\n"))")
            return try await InventoryFeature().reorderList()
        }
        #expect(reorderList == ["Folders", "Markers"])
    }

    @Test
    func diagnosesMissingRegistrationBeforeRunningFeature() throws {
        let request = RequestScope(application: AppScope())
        let check = CascadeTesting.checkRegistrations([InventoryServiceKey.self], in: request)
        try #require(check.diagnostics.count == 1)
        #expect(
            check.diagnostics[0] == """
                Missing factory registration for CascadeTestingKitTests.InventoryServiceKey. \
                Searched CascadeKit.RequestScope (depth 0) -> CascadeKit.AppScope (depth 1). \
                Register the key in one of these scopes.
                """)
    }
}
