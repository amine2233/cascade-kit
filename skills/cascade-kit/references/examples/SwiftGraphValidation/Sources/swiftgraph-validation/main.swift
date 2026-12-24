import Foundation

for fixture in Fixture.allCases {
    let snapshot = fixture.snapshot()
    let comparison = CycleComparison(snapshot)

    print("\(fixture.rawValue):")
    print("  CascadeKit: \(comparison.cascadeKitHasCycle ? "cycle found" : "no cycle")")
    print("  SwiftGraph: \(comparison.swiftGraphHasCycle ? "cycle found" : "no cycle")")

    if let cycle = comparison.swiftGraphCycle {
        let path = cycle.map { vertex in
            let node = snapshot.nodes[vertex]
            return "\(node.registration.key) (depth \(node.depth))"
        }
        print("  Cycle: \(path.joined(separator: " -> "))")
    }

    guard comparison.cascadeKitHasCycle == fixture.expectsCycle,
        comparison.swiftGraphHasCycle == fixture.expectsCycle
    else {
        let expected = fixture.expectsCycle ? "a cycle" : "no cycle"
        let message = "\(fixture.rawValue): expected both validators to report \(expected)\n"
        FileHandle.standardError.write(Data(message.utf8))
        exit(EXIT_FAILURE)
    }
}
