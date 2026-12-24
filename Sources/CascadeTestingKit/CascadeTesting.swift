import CascadeKit

/// Isolated dependency scopes and metadata checks for feature tests.
public enum CascadeTesting {
    /// Runs `operation` with fresh test defaults and inherited explicit overrides.
    ///
    /// Binds the supplied container before applying `overrides`. The caller's
    /// container is not inherited. The caller retains responsibility for teardown.
    @discardableResult
    public static func withScope<Result>(
        container: (any Container)? = nil,
        overrides: (inout DependencyValues) -> Void = { _ in },
        operation: () throws -> Result
    ) rethrows -> Result {
        try makeScope(container: container, overrides: overrides).run(operation)
    }

    /// Runs `operation` on the caller's actor with fresh test defaults and inherited explicit overrides.
    ///
    /// Binds the supplied container before applying `overrides`. The caller's
    /// container is not inherited. The caller retains responsibility for teardown.
    @discardableResult
    public static func withScope<Result>(
        container: (any Container)? = nil,
        overrides: (inout DependencyValues) -> Void = { _ in },
        isolation: isolated (any Actor)? = #isolation,
        operation: () async throws -> Result
    ) async rethrows -> Result {
        try await makeScope(container: container, overrides: overrides).run(
            isolation: isolation, operation)
    }

    private static func makeScope(
        container: (any Container)?,
        overrides: (inout DependencyValues) -> Void
    ) -> DependencyScope {
        DependencyScope.isolatedTest {
            $0.container = container
            overrides(&$0)
        }
    }
}
