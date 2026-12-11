/// An immutable snapshot of dependency bindings that can be restored later.
///
/// Overrides are copied by value; containers, reference-valued dependencies,
/// and default caches retain their identities. A scope does not own teardown.
public struct DependencyScope: Sendable {
    private let values: DependencyValues

    /// Creates a scope from explicit dependency values.
    public init(_ values: DependencyValues) {
        self.values = values
    }

    /// Captures the currently bound values.
    public static var current: Self {
        Self(DependencyValues.current)
    }

    /// Captures the current values, optionally applying overrides.
    public static func capture(_ overrides: (inout DependencyValues) -> Void = { _ in }) -> Self {
        current.derived(overrides)
    }

    /// Copies bindings while sharing the parent's container and default caches.
    public func derived(_ overrides: (inout DependencyValues) -> Void) -> Self {
        var values = values
        overrides(&values)
        return Self(values)
    }

    /// Creates a preview scope with fresh default cells, without inheriting a
    /// container. Explicit overrides are inherited; rebind a container to opt in.
    public static func isolatedPreview(_ overrides: (inout DependencyValues) -> Void = { _ in }) -> Self {
        isolated(.preview, overrides)
    }

    /// Creates a test scope with fresh default cells, without inheriting a
    /// container. Explicit overrides are inherited; rebind a container to opt in.
    public static func isolatedTest(_ overrides: (inout DependencyValues) -> Void = { _ in }) -> Self {
        isolated(.test, overrides)
    }

    private static func isolated(
        _ context: DependencyContext,
        _ overrides: (inout DependencyValues) -> Void
    ) -> Self {
        capture {
            $0.beginIsolatedScope(context)
            overrides(&$0)
        }
    }

    /// Restores the snapshot for the synchronous operation, then unwinds it.
    @discardableResult
    public func run<R>(_ operation: () throws -> R) rethrows -> R {
        try DependencyValues.$current.withValue(values, operation: operation)
    }

    /// Restores the snapshot on the caller's actor for the awaited operation.
    @discardableResult
    public func run<R>(
        isolation: isolated (any Actor)? = #isolation,
        _ operation: () async throws -> R
    ) async rethrows -> R {
        try await bind(values, isolation: isolation, operation: operation)
    }
}
