//
//  FakeGLAccess.swift
//  FakeGLAccess
//

import Testing

/// Gives one test at a time the fake GL, whose log is global and written
/// without locks: tests run in parallel, and one that reads the log would
/// see another's calls, or have it cleared under it, while two drawing at
/// once can run its buffer over.
///
/// ```swift
/// @Suite(.fakeGL) struct FakeGLTests { ... }
/// ```
///
/// On a suite, each of its tests and their cases takes its turn.
public struct FakeGLAccess: SuiteTrait, TestTrait, TestScoping {

    public var isRecursive: Bool { true }

    /// Each test case, not a suite as a whole, which would let its own
    /// tests draw at once.
    public func scopeProvider(for test: Test, testCase: Test.Case?) -> Self? {
        testCase == nil ? nil : self
    }

    public func provideScope(
        for test: Test,
        testCase: Test.Case?,
        performing function: @Sendable () async throws -> Void
    ) async throws {
        await Turns.shared.take()
        do {
            try await function()
        } catch {
            await Turns.shared.give()
            throw error
        }
        await Turns.shared.give()
    }
}

extension Trait where Self == FakeGLAccess {

    /// The test, or each test of the suite, has the fake GL to itself.
    public static var fakeGL: Self { FakeGLAccess() }
}

/// Whose turn it is with the fake GL, first come first served.
private actor Turns {

    static let shared = Turns()

    private var taken = false

    private var waiting: [CheckedContinuation<Void, Never>] = []

    func take() async {
        guard taken else {
            taken = true
            return
        }
        await withCheckedContinuation { waiting.append($0) }
    }

    func give() {
        if waiting.isEmpty {
            taken = false
        } else {
            waiting.removeFirst().resume()
        }
    }
}
