# SwiftGraph validation of declared dependencies

This standalone example compares CascadeKit's declared dependency validator with
SwiftGraph 4.0.0. Each fixture takes one snapshot without resolving any services.
The example imports every registration as a vertex, including isolated and
shadowed registrations, and every known edge as a directed arrow from dependent
to dependency.

## Run and test

Use macOS 15 or later with a Swift 6 toolchain selected in Xcode. The example uses
the local CascadeKit checkout and fetches SwiftGraph the first time it resolves
dependencies if the dependency isn't cached. The root CascadeKit package remains
dependency-free.

From the repository root:

```shell
xcrun swift run --package-path skills/cascade-kit/references/examples/SwiftGraphValidation swiftgraph-validation
xcrun swift test --package-path skills/cascade-kit/references/examples/SwiftGraphValidation
```

The executable prints:

```text
acyclic:
  CascadeKit: no cycle
  SwiftGraph: no cycle
cyclic:
  CascadeKit: cycle found
  SwiftGraph: cycle found
  Cycle: DatabaseKey (depth 0) -> RepositoryKey (depth 0) -> DatabaseKey (depth 0)
```

The cycle is shown as a closed path of registration labels. Its starting point
can vary. The executable exits unsuccessfully if either validator disagrees with
the expected cycle status for a fixture.

## What the comparison covers

The comparison checks for cycles among **known declared edges**. It does not
compare topological orders or require the validators to report the same cycle
paths or counts. Unknown requirements, missing registrations, and parent
hierarchy cycles remain CascadeKit diagnostics. Dependencies discovered only
when a factory runs are outside the snapshot.
