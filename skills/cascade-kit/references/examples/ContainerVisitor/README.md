# Container visitor example

## Declared dependency startup check

Run from the CascadeKit checkout root:

```sh
xcrun swift run --package-path skills/cascade-kit/references/examples/ContainerVisitor container-visitor --startup-check
```

Use `swift` in place of `xcrun swift` on Linux. Expected standard output:

```text
Declared dependency graph is valid.
Resolved request: main/request-42
```

The database factory explicitly declares no requirements. The typed request
factory declares the database key and receives its value when resolved.
Before resolving either service, the example checks for diagnostics and an
acyclic order. This validates declared, owner-relative registration lookups;
it does not execute factories or validate dynamic lookups, task-local
overrides, fallback defaults, or custom resolution.

## Metadata reports

Run from the CascadeKit checkout root:

```sh
swift run --package-path skills/cascade-kit/references/examples/ContainerVisitor
swift run --package-path skills/cascade-kit/references/examples/ContainerVisitor container-visitor --json
swift test --package-path skills/cascade-kit/references/examples/ContainerVisitor
```

The example uses the visitor API from the local CascadeKit v3 checkout.
The text and JSON reports use the same metadata.
They show the request before the application, with each container's local
registration counts, lifetimes, and configured shutdown hooks. The captured
scope retains the request binding and its explicit trace override after
`withDependencies` returns. The derived scope changes the context and
container, inherits the trace override, and adds a label override set
explicitly to `nil`.

```text
CascadeKit.RequestScope (depth 0): local registrations = 1 (singleton: 0, transient: 1)
  container_visitor.RequestIDKey -> Swift.String [transient, shutdown hook: no]

CascadeKit.AppScope (depth 1): local registrations = 1 (singleton: 1, transient: 0)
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

With `--json`, the example writes only the JSON report to standard output.
The same data is shown below with more compact formatting:

```json
{
  "captured": {
    "container": "CascadeKit.RequestScope",
    "context": "live",
    "defaultCachePolicy": "processWide",
    "explicitOverrides": ["container_visitor.TraceEnabledKey"]
  },
  "containers": [
    {
      "depth": 0,
      "registrations": [
        {
          "hasShutdownHook": false,
          "key": "container_visitor.RequestIDKey",
          "lifetime": "transient",
          "service": "Swift.String"
        }
      ],
      "singleton": 0,
      "total": 1,
      "transient": 1,
      "type": "CascadeKit.RequestScope"
    },
    {
      "depth": 1,
      "registrations": [
        {
          "hasShutdownHook": true,
          "key": "container_visitor.DatabaseKey",
          "lifetime": "singleton",
          "service": "Swift.String"
        }
      ],
      "singleton": 1,
      "total": 1,
      "transient": 0,
      "type": "CascadeKit.AppScope"
    }
  ],
  "derived": {
    "container": "CascadeKit.AppScope",
    "context": "test",
    "defaultCachePolicy": "uncachedTest",
    "explicitOverrides": [
      "container_visitor.TraceEnabledKey",
      "container_visitor.TraceLabelKey"
    ]
  }
}
```

An empty container still has its own row, with zero counts and an empty
`registrations` array. JSON uses `"container": null` for an unbound scope
and `"explicitOverrides": []` when there are no explicit overrides.
JSON is deterministic for equivalent metadata in the same build.

Use `container.inspect(&visitor)` with a `ContainerMetadataVisitor`, or read
`scope.metadata`, to compare key metatypes and container identities in process.
Exported type names are presentation labels: they can collide or change across
builds, so do not use them as unique or durable identifiers.
Registrations are factories added through `Container.register`, including any
shadowed registration on a parent; direct `ServiceStorage` entries are excluded.
An override is a key explicitly assigned in the dependency values, including an
inherited assignment or optional `nil`. A registration, a default, or a cache
entry alone is not an override.

Each container contributes a separate storage snapshot. Inspection runs no
factories, defaults, or shutdown hooks and shows no values. A configured
shutdown hook only means a callback was supplied during registration; it does
not imply the hook will run.
