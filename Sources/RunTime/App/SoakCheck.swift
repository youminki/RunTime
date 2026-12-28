import AppKit
import Combine
import UsageCore

/// 오래 켜 두기 점검 (`--soak-check [분]`): 들쭉날쭉한 속도로 단계를 계속 바꾸며 메뉴바 러너와 꺼낸 펫을 함께 돌려,
/// 메모리가 쌓이는지, 펫이 화면 밖으로 나가거나 멈추는지, CPU를 얼마나 쓰는지 본다.
enum SoakCheck {
    private struct Usage {
        let megabytes: Double
        let cpuSeconds: Double
        /// 실행한 명령 수(백만). CPU 시간은 다른 일로 바쁠 때 클럭이 올라 짧아지므로 일의 양은 이것으로 견준다.
        let instructions: Double
    }

    static func run(minutes requested: Double, done: @escaping (Bool) -> Void) {
        // 처음과 끝을 견주는 구간이 들어갈 만큼은 돌린다
        let minutes = max(requested, 1)
        let pet = DesktopPet.shared, animator = SpriteAnimator()
        var character = Runner.cat.character
        // RUNTIME_PET_SHEET에 --petdex-extract로 자른 폴더를 주면 그 그림 펫으로 본다
        if let folder = ProcessInfo.processInfo.environment["RUNTIME_PET_SHEET"], let rig = SheetRig(folder: URL(fileURLWithPath: folder)) {
            character = RunnerCharacter(key: "sheet:" + folder, name: "시트", sound: "시트", rig: FittedRig(rig), fixedTheme: .natural)
        }
        var display = SpriteDisplay.normal(.standing), tempo = 1.0
        pet.displayProvider = { display }
        pet.tempoProvider = { tempo }
        pet.modeProvider = { .roam }
        pet.characterProvider = { character }
        pet.companionProvider = { Runner.dog.character }
        // 실제 커서가 펫 가까이 있으면 펫이 멈춘다
        pet.pointerForCheck = CGPoint(x: -100_000, y: -100_000)
        animator.characterProvider = { character }
        animator.livelinessProvider = { .lively }
        var tricks = 0, changes = 0, strays = 0, stuck = 0, longestStuck = 0
        let performed = SpriteAnimator.performed.sink { _ in tricks += 1 }
        pet.show()

        let start = Date(), end = start.addingTimeInterval(minutes * 60)
        var steadier = PaceSteadier(), target = CatState.running, nextTarget = start
        var last = (spot: pet.position, frame: pet.panelFrame), settled: Usage?
        let reportEvery = min(60, minutes * 30)
        var nextReport = start.addingTimeInterval(reportEvery)
        // 처음과 끝에 똑같이 달리게 해 하는 일의 양을 견준다. 가운데는 그때그때 움직임이 달라 쌓이는 문제를 가릴 수 없다
        let probe = min(40, minutes * 15)
        var fresh: Double?, probed: (at: Date, usage: Usage)?, reported = (at: start, usage: usage()), moves = (interval: 0, all: 0)
        func startProbe(_ now: Date) {
            // 같은 자리에서 출발한다. 자리를 옮기면 1분 동안 쉬거나 돌아서지 않는다
            pet.place(along: 200, heading: 1)
            probed = (now, usage())
        }
        func endProbe(_ now: Date) -> Double? {
            defer { probed = nil }
            return probed.map { (usage().instructions - $0.usage.instructions) / now.timeIntervalSince($0.at) }
        }
        let timer = Timer(timeInterval: 0.5, repeats: true) { timer in
            let now = Date()
            let elapsed = now.timeIntervalSince(start), left = end.timeIntervalSince(now)
            let probing = elapsed < probe + 5 || left < probe + 5
            if probed == nil, fresh == nil ? elapsed >= 5 : left <= probe { startProbe(now) }
            if fresh == nil, elapsed >= probe + 5 { fresh = endProbe(now) }
            if probing {
                (target, nextTarget) = (.running, now)
            } else if now >= nextTarget {
                target = CatState.allCases.randomElement() ?? .running
                nextTarget = now.addingTimeInterval(.random(in: 1...12))
            }
            let steady = steadier.steady(target, tempo: probing ? 1 : .random(in: 0.7...1.3), style: .normal, now: now)
            let level: UsageAlertLevel = probing || Int(elapsed) % 60 < 50 ? .normal : .tired
            let next = SpriteDisplay(state: steady.state, level: level)
            if next != display { changes += 1 }
            (display, tempo) = (next, steady.tempo)
            animator.set(display: display)
            animator.setTempo(tempo)

            let position = pet.position
            if !position.x.isFinite || !position.lift.isFinite || !pet.homeFrame.insetBy(dx: -1, dy: -1).contains(pet.panelFrame) { strays += 1 }
            // 걸을 단계인데도 자리가 그대로인 시간. 잠깐 쉬는 것은 정상이다
            let frame = pet.panelFrame
            let moved = abs(position.x - last.spot.x) > 0.5 || position.lift != last.spot.lift || abs(frame.midY - last.frame.midY) > 0.5
            stuck = steady.state.isMoving && !moved ? stuck + 1 : 0
            longestStuck = max(longestStuck, stuck)
            moves = (moves.interval + (moved ? 1 : 0), moves.all + 1)
            last = (position, frame)

            guard now >= nextReport || now >= end else { return }
            nextReport = nextReport.addingTimeInterval(reportEvery)
            let current = usage()
            let share = Double(moves.interval) / Double(max(moves.all, 1))
            print(String(format: "%4.1f분  메모리 %.0fMB  CPU %.1f%% (걸은 시간 %.0f%%)  단계 %d번  장난 %d번  화면 밖 %d번  멈춤 최대 %.1f초",
                         elapsed / 60, current.megabytes, (current.cpuSeconds - reported.usage.cpuSeconds) / now.timeIntervalSince(reported.at) * 100,
                         share * 100, changes, tricks, strays, Double(longestStuck) / 2))
            fflush(stdout)
            (reported, moves) = ((now, current), (0, 0))
            // 처음에는 쓰는 그림을 채우느라 는다. 절반이 지난 뒤부터 견준다
            if settled == nil, elapsed >= minutes * 30 { settled = current }
            guard now >= end else { return }
            timer.invalidate()
            performed.cancel()
            pet.hide()
            let growth = current.megabytes - (settled?.megabytes ?? current.megabytes)
            let worn = endProbe(now) ?? 0
            print(String(format: "뒤 절반에 는 메모리 %.0fMB, 똑같이 달릴 때 1초에 실행한 명령 처음 %.0f백만 끝 %.0f백만", growth, fresh ?? 0, worn))
            done(growth < 30 && worn < (fresh ?? 0) * 1.3 && strays == 0 && longestStuck < 60 && changes > 0)
        }
        RunLoop.main.add(timer, forMode: .common)
    }

    private static func usage() -> Usage {
        var vm = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        _ = withUnsafeMutablePointer(to: &vm) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        var spent = rusage()
        getrusage(RUSAGE_SELF, &spent)
        let seconds = Double(spent.ru_utime.tv_sec + spent.ru_stime.tv_sec) + Double(spent.ru_utime.tv_usec + spent.ru_stime.tv_usec) / 1_000_000
        var info = rusage_info_v4()
        _ = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
        }
        return Usage(megabytes: Double(vm.phys_footprint) / 1_048_576, cpuSeconds: seconds,
                     instructions: Double(info.ri_instructions) / 1_000_000)
    }
}
