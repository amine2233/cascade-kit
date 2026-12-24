# Container visitor example

Run from the CascadeKit checkout root:

```sh
swift run --package-path skills/cascade-kit/references/examples/ContainerVisitor
```

The example uses the local checkout for the unreleased visitor API.
`RequiredKeysVisitor` checks that the request ID and database factories are
registered before work begins. `ContainerDescriptionVisitor` then lists each
scope's local keys, request first. Both visitors leave the factories uncalled:

```text
RequestScope (depth 0): RequestIDKey
AppScope (depth 1): DatabaseKey
```
