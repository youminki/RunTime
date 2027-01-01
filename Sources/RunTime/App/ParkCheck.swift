import DesignSyncCore
import Foundation

/// `--park-check`: 창이 닫힌 동안 피그마 기록을 메모리에서 내려놓아도 잃는 것이 없는지 본다.
@MainActor
enum ParkCheck {
    static func run() {
        Task {
            var failed = 0
            func expect(_ ok: Bool, _ what: String) {
                if !ok { failed += 1 }
                print("\(ok ? "OK  " : "FAIL") \(what)")
            }
            let sync = DesignSync.shared
            guard let event = sync.history.events.first(where: { !sync.history.isApplied($0) }) else {
                print("FAIL 고칠 변경이 기록에 없습니다")
                exit(1)
            }
            sync.setApplied([event.id], true)
            expect(!sync.parkNow(), "저장이 끝나기 전에는 내려놓지 않는다")
            sync.flush()
            let unseen = sync.unseenCount
            let other = sync.history.events.first { !sync.history.seen.contains($0.id) }
            // 내려놓은 동안 고칠 것까지 미리 더해, 다시 읽은 기록과 통째로 견준다
            var edited = sync.history
            edited.applied.remove(event.id)
            if let other { edited.seen.insert(other.id) }
            await wait { sync.parkNow() }
            expect(sync.loading && sync.history.events.isEmpty, "저장 뒤에는 내려놓는다")
            expect(sync.unseenCount == unseen, "내려놓은 동안에도 확인 안 한 수가 같다 (\(unseen))")
            sync.windowOpened()
            // 읽는 중에 고친다
            sync.setApplied([event.id], false)
            if let other { sync.markSeen([other.id]) }
            await wait { !sync.loading }
            expect(!sync.loading && sync.loadError == nil, "창을 열면 다시 읽는다")
            expect(sync.history == edited, "읽는 중에 고친 것까지 기록 내용이 모두 같다 (변경 \(edited.events.count)건)")
            sync.flush()
            expect((try? DesignHistoryFile.load()).map { $0.seen == edited.seen && $0.applied == edited.applied } == true, "파일에도 남는다")
            expect(!sync.parkNow(), "창이 열려 있으면 내려놓지 않는다")
            print(failed == 0 ? "모두 통과" : "실패 \(failed)건")
            exit(failed == 0 ? 0 : 1)
        }
    }

    private static func wait(until done: () -> Bool) async {
        for _ in 0..<100 where !done() { try? await Task.sleep(nanoseconds: 100_000_000) }
    }
}
