# Container visitor example

Run from the CascadeKit checkout root:

```sh
swift run --package-path skills/cascade-kit/references/examples/ContainerVisitor
```

The example uses the local checkout for the unreleased visitor API.
`RequiredKeysVisitor` checks that the request ID and database factories are
registered before work begins. The container's `inspectionDescription` shows
the request's transient registration before the application's singleton with a
configured shutdown hook. The captured scope retains the request binding and
its explicit trace override after `withDependencies` returns. The derived scope
changes the context and container, inherits the trace override, and adds a
label override set explicitly to `nil`.

```text
CascadeKit.RequestScope (depth 0):
  container_visitor.RequestIDKey -> Swift.String [transient, shutdown hook: no]
CascadeKit.AppScope (depth 1):
  container_visitor.DatabaseKey -> Swift.String [singleton, shutdown hook: yes]

Captured bindings:
DependencyScope (context: live, default cache: processWide):
  Container: CascadeKit.RequestScope
  Explicit overrides: container_visitor.TraceEnabledKey

Derived bindings:
DependencyScope (context: test, default cache: uncachedTest):
  Container: CascadeKit.AppScope
  Explicit overrides: container_visitor.TraceEnabledKey, container_visitor.TraceLabelKey
```

Use `container.inspect(&visitor)` with a `ContainerMetadataVisitor`, or read
`scope.metadata`, to compare typed keys and container identities in code.
Registrations are factories added through `Container.register`, including any
shadowed registration on a parent; direct `ServiceStorage` entries are excluded.
An override is a key explicitly assigned in the dependency values, including an
inherited assignment or optional `nil`. A registration, a default, or a cache
entry alone is not an override.

Each container contributes a separate storage snapshot. Inspection runs no
factories, defaults, or shutdown hooks and shows no values. It cannot determine
what a key will resolve to, what a factory depends on, whether a default is
cached, or whether a configured shutdown hook will run.
