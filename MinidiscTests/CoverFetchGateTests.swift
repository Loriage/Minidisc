import Testing
@testable import Minidisc

@Suite("CoverFetchGate")
struct CoverFetchGateTests {
    @Test("Cancellation racing with permit handoff preserves the queue and capacity", arguments: [1, 3, 4])
    func concurrentCancellationAndRelease(limit: Int) async throws {
        let gate = CoverFetchGate(limit: limit)
        for round in 0..<12 {
            for _ in 0..<limit { try await gate.acquire() }
            let waiters = (0..<64).map { _ in
                Task.detached {
                    try await gate.acquire()
                    await Task.yield()
                    await gate.release()
                }
            }
            let deadline = ContinuousClock.now + .seconds(2)
            while await gate.waitingCount() < waiters.count, ContinuousClock.now < deadline {
                await Task.yield()
            }
            let queued = await gate.waitingCount()
            let cancellation = Task.detached {
                for i in waiters.indices where (round + i) % 4 != 0 { waiters[i].cancel() }
            }
            for _ in 0..<limit { await gate.release() }
            await cancellation.value
            for (i, waiter) in waiters.enumerated() {
                do {
                    try await waiter.value
                } catch is CancellationError {
                    #expect((round + i) % 4 != 0)
                }
            }
            #expect(queued == waiters.count)
            #expect(await gate.waitingCount() == 0)
            #expect(await gate.availablePermitCount() == limit)
        }
    }

    @Test("Cancelling a queued waiter removes it and returns full capacity")
    func cancelledWaiterReturnsCapacity() async throws {
        let gate = CoverFetchGate(limit: 1)
        try await gate.acquire()

        let waiter = Task {
            do {
                try await gate.acquire()
                await gate.release()
                return false
            } catch is CancellationError {
                return true
            } catch {
                return false
            }
        }

        var registered = false
        for _ in 0..<100 {
            if await gate.waitingCount() == 1 {
                registered = true
                break
            }
            await Task.yield()
        }
        #expect(registered)

        waiter.cancel()
        let observedCancellation = await waiter.value
        let remainingWaiters = await gate.waitingCount()
        let availableWhileHeld = await gate.availablePermitCount()

        #expect(observedCancellation)
        #expect(remainingWaiters == 0)
        #expect(availableWhileHeld == 0)

        await gate.release()
        let restoredCapacity = await gate.availablePermitCount()
        #expect(restoredCapacity == 1)
    }
}
