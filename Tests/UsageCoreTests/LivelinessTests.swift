import Foundation
import Testing
@testable import UsageCore

@Suite struct LivelinessTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    /// 1초마다 단계를 넣고 보이는 단계를 모은다.
    private func shown(_ targets: [CatState], _ style: Liveliness) -> [CatState] {
        var steadier = PaceSteadier()
        return targets.enumerated().map { second, state in
            steadier.steady(state, tempo: 1.2, style: style, now: start.addingTimeInterval(Double(second))).state
        }
    }

    private func changes(_ states: [CatState]) -> Int { zip(states, states.dropFirst()).filter { $0 != $1 }.count }

    @Test func livelyFollowsEveryChange() {
        let targets: [CatState] = [.standing, .rainbow, .walking, .looking, .dashing, .standing]
        #expect(shown(targets, .lively) == targets)
    }

    @Test func normalIgnoresShortSpikes() {
        let jittery = (0..<30).map { $0 % 2 == 0 ? CatState.running : .dashing }
        #expect(changes(shown(jittery, .lively)) == 29)
        #expect(changes(shown(jittery, .normal)) == 0)
    }

    @Test func normalClimbsOneStepAtATime() {
        let states = shown([.standing] + Array(repeating: .rainbow, count: 12), .normal)
        #expect(states[1] == .running && states.last == .rainbow)
        let steps = states.map { CatState.allCases.firstIndex(of: $0)! }
        #expect(zip(steps.dropFirst(), steps.dropFirst(2)).allSatisfy { $1 - $0 <= 1 })
    }

    @Test func normalSlowsDownAfterAWhileAndStopsAtOnce() {
        let states = shown([.running] + Array(repeating: .walking, count: 7) + [.standing], .normal)
        #expect(states[5] == .running && states[7] == .walking && states[8] == .standing)
    }

    @Test func calmOnlyWalksAndNeverLooksAround() {
        let targets: [CatState] = [.standing, .rainbow, .rainbow, .dashing, .looking, .looking, .looking, .looking, .looking]
        let states = shown(targets, .calm)
        #expect(Set(states) == [.standing, .walking])
        #expect(states.last == .standing)
    }

    @Test func calmKeepsWalkingThroughShortPauses() {
        let typing = (0..<20).map { $0 % 4 < 2 ? CatState.running : .standing }
        #expect(changes(shown(typing, .calm)) == 0)
    }

    @Test func normalLooksAroundOnlyAfterAWhile() {
        let states = shown([.standing] + Array(repeating: .looking, count: 6), .normal)
        #expect(states[3] == .standing && states[6] == .looking)
        #expect(!shown([.walking, .looking, .standing, .looking, .standing], .normal).contains(.looking))
    }

    @Test func waitingAndSleepingAreNeverDelayed() {
        for style in Liveliness.allCases {
            #expect(shown([.running, .waiting, .running, .sleeping], style)[1] == .waiting)
            #expect(shown([.walking, .sleeping, .walking], style) == [.walking, .sleeping, .walking])
        }
    }

    @Test func heldStageUsesItsOwnTempo() {
        var steadier = PaceSteadier()
        _ = steadier.steady(.running, tempo: 1.2, style: .normal, now: start)
        #expect(steadier.steady(.running, tempo: 1.2, cruise: 0.8, style: .normal, now: start).tempo == 1.2)
        #expect(steadier.steady(.dashing, tempo: 1.2, cruise: 0.8, style: .normal, now: start).tempo == 0.8)
        #expect(steadier.steady(.waiting, tempo: 1, style: .calm, now: start).tempo == 1)
        #expect(steadier.steady(.standing, tempo: 1, style: .calm, now: start).tempo == 0.7)
    }

    @Test func climbsOnTimeWhenOnlyCheckedWhenAsked() {
        var steadier = PaceSteadier(), now = start
        var state = steadier.steady(.rainbow, tempo: 1, style: .normal, now: now).state
        _ = steadier.steady(.standing, tempo: 1, style: .normal, now: now)
        state = steadier.steady(.rainbow, tempo: 1, style: .normal, now: now).state
        #expect(state == .running)
        while let next = steadier.nextCheck {
            now = next
            state = steadier.steady(.rainbow, tempo: 1, style: .normal, now: now).state
        }
        #expect(state == .rainbow && now == start.addingTimeInterval(6))
    }

    @Test func clockMovedBackDoesNotFreezeTheStage() {
        var steadier = PaceSteadier()
        _ = steadier.steady(.running, tempo: 1, style: .normal, now: start)
        _ = steadier.steady(.walking, tempo: 1, style: .normal, now: start)
        let back = start.addingTimeInterval(-3600)
        #expect(steadier.steady(.walking, tempo: 1, style: .normal, now: back).state == .running)
        #expect(steadier.steady(.walking, tempo: 1, style: .normal, now: back.addingTimeInterval(5)).state == .walking)
    }

    @Test func tellsWhenToLookAgain() {
        var steadier = PaceSteadier()
        _ = steadier.steady(.walking, tempo: 1, style: .calm, now: start)
        #expect(steadier.nextCheck == nil)
        #expect(steadier.steady(.standing, tempo: 1, style: .calm, now: start).state == .walking)
        #expect(steadier.nextCheck == start.addingTimeInterval(3))
        #expect(steadier.steady(.standing, tempo: 1, style: .calm, now: start.addingTimeInterval(3)).state == .standing)
        #expect(steadier.nextCheck == nil)
    }

    @Test func calmSkipsMinorReactionsWithoutBlockingMilestones() {
        var reactions = UsageReactions()
        reactions.use(.calm)
        func input(_ percent: Double, projects: Int, at second: Double) -> UsageReactions.Input {
            .init(rate: 0, runThreshold: 2_000, idleSeconds: 0, sessionPercent: percent, sessionWindow: "a",
                  activeProjects: projects, now: start.addingTimeInterval(second))
        }
        #expect(reactions.update(input(10, projects: 1, at: 0)) == nil)
        #expect(reactions.update(input(10, projects: 2, at: 3)) == nil)
        #expect(reactions.update(input(26, projects: 2, at: 6)) == .sessionMilestone(25))
    }
}
