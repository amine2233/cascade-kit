# [3.0.0](https://github.com/amine2233/cascade-kit/compare/2.0.0...3.0.0)

- Added immutable Sendable DependencyScope with capture, derivation, synchronous/asynchronous run and isolated test/preview caches.
- Added request-owned shutdown. **Behavior change:** singleton re-registration retires the old instance, invokes its hook and uses the new factory on the next resolution.
- Factories now execute outside cell locks; concurrent resolution still builds once. Cycles spanning cached cells and uncached test defaults fail fast.
- Fixed optional-valued dependency precedence: an absent override now falls through to a registration or context default; an explicitly assigned `nil` still wins.
- Lifecycle contract: stop service use and resolution before replacement or shutdown. Existing dynamic bindings, access-time injection and deployment targets remain unchanged.
- Added Visitor-based inspection of container registrations and captured scopes, plus runnable metrics, shutdown-hook audit, and JSON reporting examples.
- Added declared dependency graph validation, cycle diagnostics, dependency-first ordering, and Mermaid and Graphviz exports. An optional standalone example compares cycle detection with SwiftGraph; CascadeKit core remains dependency-free.
- Added the opt-in `CascadeTestingKit` product for isolated app tests and checks for required registrations and explicit overrides.

# [2.0.0](https://github.com/amine2233/cascade-kit/compare/1.0.0...2.0.0) (2026-10-10)


## Breaking Changes


* reset for release to v2 (#10) [BREAKING CHANGE] ([039cc6b](https://github.com/amine2233/cascade-kit/commit/039cc6be2780a6d73aeef5cb4fb80ae599903c7f))


## Features


* add cascade-kit agent skill and Claude Code plugin manifest ([3cdc89f](https://github.com/amine2233/cascade-kit/commit/3cdc89f6029e613d33793680ac1f5da37a0a8726))
* proposals 0007 0009 (#9) ([cc0771e](https://github.com/amine2233/cascade-kit/commit/cc0771e4f6759d4aea9d83ce8140936fd37d7dff))
* cache testValue per test scope and build liveValue once ([602f563](https://github.com/amine2233/cascade-kit/commit/602f5632779fd9d80f4f4afa22d46739f3b1b14d))
* add throwing resolve and CascadeKitError (#8) ([04154c4](https://github.com/amine2233/cascade-kit/commit/04154c48afde02a750d649b2dab638f54c443059))
* proposal 0004 withdependencies isolation (#7) ([3ce17d6](https://github.com/amine2233/cascade-kit/commit/3ce17d6ee9b7096bd3469aa04d767ac9f4386856))
* build singletons once and add shutdown hooks (#6) ([09f50a9](https://github.com/amine2233/cascade-kit/commit/09f50a9f41d6f3924198aa74ba4b24f33c91a84e))
* rename Storage, Application and Request to ServiceStorage, AppScope and RequestScope (#5) ([568dd31](https://github.com/amine2233/cascade-kit/commit/568dd31529df314fc669a3174cbf622d2be89292))
* bridge Container registrations into @Dependency resolution (#4) ([9c9bb76](https://github.com/amine2233/cascade-kit/commit/9c9bb769527ec2b56415d4a5bad885bc4f20370d))


# 1.0.0 (2026-06-24)


## Features


* init project ([a93580e](https://github.com/amine2233/cascade-kit/commit/a93580e5c3c57e9e2f1c6fe02e6fb743882121af))


