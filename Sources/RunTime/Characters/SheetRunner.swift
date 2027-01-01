import AppKit
import GameCore
import ImageIO
import UniformTypeIdentifiers

/// 자세별 프레임 PNG가 든 폴더로 그리는 러너 (Petdex 펫).
/// 폴더에는 `frames.json`과 `idle_0.png`, `run_0.png`, `sad_0.png`, `wait_0.png`, `wave_0.png` … 가 있다.
/// 서 있기·달리기 칸(`w`×`h`)이 기준 크기이고, 그보다 넓은 줄(누운 자세 등)은 `rects`의 자리에 같은 배율로 그린다.
struct SheetRig: CharacterRig {
    let folder: URL
    let palette = CharacterPalette(body: .white, belly: .white, dark: .black)
    var isPicture: Bool { true }
    private let meta: SheetFrames.Meta

    init?(folder: URL) {
        guard let meta = SheetFrames.meta(folder) else { return nil }
        self.folder = folder
        self.meta = meta
    }

    func draw(_ s: Sketch) {
        let pose = s.pose
        // 원하는 줄이 비었으면 뒤의 줄을 쓴다
        let order: [String]
        switch pose.activity {
        case .walk, .run: order = pose.jump != nil ? ["jump", "run", "idle"] : pose.leftward != SheetFrames.facesLeft(folder, row: "run") && SheetFrames.runsLeft(folder)
            ? ["runLeft", "run", "idle"] : ["run", "idle"]
        case .stand:
            order = pose.wave != nil ? ["wave", "idle", "run"] : pose.review != nil ? ["review", "idle", "run"]
                : pose.waiting ? ["wait", "idle", "run"] : ["idle", "run"]
        // 한도 80%는 기다리는 줄(고개 갸웃), 95%는 슬픔 줄(고개 숙임)
        case .sit: order = pose.sad ? ["sad", "wait", "idle"] : ["wait", "sad", "idle"]
        // 시트에 잠자는 줄이 없어 서 있기 줄을 천천히 돌린다 (말풍선 Z가 잠을 알린다)
        case .sleep: order = ["idle", "wait"]
        }
        guard let (row, frames, steps) = SheetFrames.playable(folder, rows: order) else { return }
        func loop(_ value: CGFloat?) -> CGFloat { (value ?? 0) - floor(value ?? 0) }
        let cycle = switch row {
        case "wave": loop(pose.wave)
        case "review": loop(pose.review)
        case "jump": min(max(pose.jump ?? 0, 0), 0.999)
        // 살펴보기 줄 대신 서 있으면 살펴보기의 긴 주기가 아니라 서 있을 때의 빠르기로 숨 쉰다
        case "idle" where pose.review != nil: loop(pose.review.map { $0 / 2 })
        default: pose.cycle
        }
        let image = frames.images[steps[min(Int(cycle * CGFloat(steps.count)), steps.count - 1)]]
        // 출력 1px이 차지할 설계 단위. 기준 칸의 키를 목표 키에 맞춘다.
        let unit = FittedRig.targetHeight / CGFloat(max(meta.h, 1))
        let base = CGRect(x: FittedRig.targetCenterX - CGFloat(meta.w) * unit / 2, y: Stage.ground - FittedRig.targetHeight,
                          width: CGFloat(meta.w) * unit, height: FittedRig.targetHeight)
        var rect = meta.rects?[row].flatMap { r in
            r.count == 4 ? CGRect(x: base.minX + CGFloat(r[0]) * unit, y: base.minY + CGFloat(r[1]) * unit,
                                  width: CGFloat(r[2]) * unit, height: CGFloat(r[3]) * unit) : nil
        } ?? base
        // 달리기 줄을 못 써 서 있는 그림으로 달리면 통통 튀어 달리는 것처럼 보이게 한다
        if row == "idle", pose.activity == .walk || pose.activity == .run {
            rect.origin.y -= abs(sin(tau * pose.cycle)) * (pose.activity == .run ? 1.6 : 0.8)
        }
        // 크기 맞춤과 효과 위치는 투명한 여백을 뺀 그림 영역으로 잰다. 줄마다 하나라 프레임끼리 흔들리지 않는다.
        let c = frames.content
        let content = CGRect(x: rect.minX + c.minX * rect.width, y: rect.minY + c.minY * rect.height,
                             width: c.width * rect.width, height: c.height * rect.height)
        // 왼쪽 달리기 줄처럼 그림이 왼쪽을 보면 뒤집어 오른쪽을 보게 한다. 왼쪽으로 갈 때는 장면이 그림 영역 가운데를 축으로 다시 뒤집으므로, 같은 축으로 미리 뒤집어
        // 두면 시트에 그린 자리 그대로 나온다 (기준 칸 가운데로 뒤집으면 그 차이의 두 배만큼 옆으로 밀린다)
        let mirrored = SheetFrames.facesLeft(folder, row: row)
        if mirrored { rect.origin.x = 2 * content.midX - rect.maxX }
        s.add(Part(path: CGPath(rect: content, transform: nil), fill: false, stroke: 0, role: .body,
                   image: image, imageRect: rect, imageMirrored: mirrored))
    }
}

/// 시트 러너 프레임 캐시. 메인 스레드에서만 쓴다.
/// 줄을 처음 쓸 때 프레임마다 그림 영역을 재어 합친다. 잴 때 푼 픽셀은 버리고, 그린 프레임만 풀린 채 남는다.
enum SheetFrames {
    struct Meta: Codable {
        let w: Int
        let h: Int
        let counts: [String: Int]
        /// 기준 칸과 자리가 다른 줄의 [x, y, w, h]. 기준 칸의 왼쪽 위에서 잰 출력 픽셀이다.
        var rects: [String: [Int]]?
        /// 자르는 방식의 판. 지금 판(`PetdexAtlas.version`)보다 낮으면 시트를 다시 받아 자른다.
        var version: Int?
    }

    /// 한 줄의 프레임과, 모든 프레임에서 그림이 있는 영역을 합친 것 (이미지 크기에 대한 비율, 위가 0).
    struct Row {
        let images: [CGImage]
        let content: CGRect
        let shapes: [SheetLoop.Shape]
    }

    static let rows = ["idle", "run", "runLeft", "sad", "wait", "wave", "jump", "review"]

    private static var metas: [URL: Meta] = [:]
    private static var cache: [String: Row] = [:]
    private static var leftward: [URL: Bool] = [:]
    private static var backward: [URL: Bool] = [:]
    /// 줄마다 되풀이할 장면 순서. 쓰지 않는 줄은 빈 배열.
    private static var loops: [String: [Int]] = [:]

    static func meta(_ folder: URL) -> Meta? {
        dispatchPrecondition(condition: .onQueue(.main))
        if let meta = metas[folder] { return meta }
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("frames.json")),
              let meta = try? JSONDecoder().decode(Meta.self, from: data) else { return nil }
        metas[folder] = meta
        return meta
    }

    /// `rows` 순서대로 보며 되풀이해도 되는 첫 줄과 그 장면 순서.
    static func playable(_ folder: URL, rows: [String]) -> (row: String, frames: Row, steps: [Int])? {
        for row in rows {
            guard let found = frames(folder, rows: [row])?.frames else { continue }
            let key = "\(folder.path)/\(row)"
            let steps = loops[key] ?? loop(row, found, folder: folder)
            loops[key] = steps
            if !steps.isEmpty { return (row, found, steps) }
        }
        // 고른 줄이 모두 되풀이하기 어려우면 있는 그대로 돌린다
        return frames(folder, rows: rows).map { ($0.row, $0.frames, Array($0.frames.images.indices)) }
    }

    /// 되풀이하기 어려워 다른 줄로 대신하는 줄인지 (점검용).
    static func skips(_ folder: URL, row: String) -> Bool {
        _ = playable(folder, rows: [row])
        return loops["\(folder.path)/\(row)"]?.isEmpty ?? false
    }

    private static func loop(_ row: String, _ found: Row, folder: URL) -> [Int] {
        func idle() -> [SheetLoop.Shape]? { frames(folder, rows: ["idle"])?.frames.shapes }
        switch row {
        // 서 있기를 버리면 달리기 줄로 넘어가 제자리에서 뛴다
        case "idle": return SheetLoop.calm(found.shapes) ?? Array(found.images.indices)
        case "wait", "review": return SheetLoop.calm(found.shapes, idle: idle()) ?? []
        case "sad":
            // 기다리기 줄에 불꽃을 그린 시트는 경고 줄도 공격 장면이다
            if let idle = idle(), let wait = frames(folder, rows: ["wait"])?.frames.shapes, SheetLoop.isFlashy(wait, than: idle) { return [] }
            return SheetLoop.settled(found.shapes) ?? []
        case "run", "runLeft":
            guard let idle = idle(), !SheetLoop.isRun(found.shapes, idle: idle) else { return Array(found.images.indices) }
            return []
        default: return Array(found.images.indices)
        }
    }

    /// `rows` 순서대로 보며 프레임이 있는 첫 줄. 손 흔들기 줄이 생기기 전에 받은 펫은 그 줄이 없다.
    static func frames(_ folder: URL, rows: [String]) -> (row: String, frames: Row)? {
        guard let meta = meta(folder) else { return nil }
        for row in rows where (meta.counts[row] ?? 0) > 0 {
            let key = "\(folder.path)/\(row)"
            if let cached = cache[key] {
                if cached.images.isEmpty { continue }   // PNG를 못 읽은 줄
                return (row, cached)
            }
            var images: [CGImage] = []
            var content = CGRect.null
            var shapes: [SheetLoop.Shape] = []
            for i in 0..<(meta.counts[row] ?? 0) {
                guard let source = CGImageSourceCreateWithURL(folder.appendingPathComponent("\(row)_\(i).png") as CFURL, nil),
                      let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
                else { continue }
                let clean = withoutStrays(image)
                images.append(clean)
                // 재기만 할 그림은 풀린 픽셀을 붙들지 않게 따로 만든다
                let probe = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCache: false] as CFDictionary)
                let (box, area) = Self.extent(of: clean === image ? probe ?? image : clean)
                content = content.union(box)
                // 줄마다 그림 크기가 달라 기준 칸의 키로 재야 서로 견줄 수 있다
                let w = Double(clean.width) / Double(max(meta.h, 1)), h = Double(clean.height) / Double(max(meta.h, 1))
                shapes.append(.init(width: box.width * w, height: box.height * h, area: area * w * h,
                                    center: (box.midX - 0.5) * w))
            }
            let loaded = Row(images: images, content: content.isNull ? CGRect(x: 0, y: 0, width: 1, height: 1) : content, shapes: shapes)
            cache[key] = loaded
            ImageEyes.register(images)
            if !images.isEmpty { return (row, loaded) }
        }
        return nil
    }

    /// 규격과 반대로 왼쪽을 보게 그린 시트 (Petdex 슬러그). `RunFacing`이 놓치는 것이 있어 눈으로 확인한 것을 적는다.
    /// 값이 true면 모든 줄이, false면 달리기 줄만 왼쪽을 본다.
    private static let reversed: [String: Bool] = ["tanjiro": true, "nobu-4": true, "ribbon-pig": true,
                                                "tanjiro-kamado": false, "nezuko-kamado": false, "giyu-tomioka": false,
                                                "zenitsu-agatsuma": false]

    /// 사용자가 좌우를 뒤집은 펫.
    private static var flipped: Set<URL> = []

    static func setFlipped(_ on: Bool, _ folder: URL) {
        if on { flipped.insert(folder) } else { flipped.remove(folder) }
    }

    /// 이 줄의 그림이 왼쪽을 보는지.
    static func facesLeft(_ folder: URL, row: String) -> Bool {
        // 자동 판정은 달리기 줄에만 걸리고 줄 두 개를 모두 읽어야 해서, 달리기를 그릴 때만 본다
        let isRun = row == "run" || row == "runLeft"
        let reversed = reversed[folder.lastPathComponent] ?? (isRun && runsBackward(folder) ? false : nil)
        let left = switch row {
        case "run": reversed != nil
        case "runLeft": reversed == nil
        default: reversed ?? false
        }
        return left != flipped.contains(folder)
    }

    /// 오른쪽 달리기 줄도 왼쪽 줄처럼 왼쪽을 보게 그린 시트인지.
    static func runsBackward(_ folder: URL) -> Bool {
        if let known = backward[folder] { return known }
        guard let run = frames(folder, rows: ["run"])?.frames, let left = frames(folder, rows: ["runLeft"])?.frames else { return false }
        let result = !runsLeft(folder)
            && RunFacing.looksLeft(run: run.images.compactMap(picture), left: left.images.compactMap(picture))
        backward[folder] = result
        return result
    }

    private static func picture(_ image: CGImage) -> RunFacing.Picture? {
        let w = image.width, h = image.height
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let cg = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                     space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            cg.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        return drawn ? .init(pixels: pixels, width: w, height: h) : nil
    }

    /// 시트의 옆 칸에서 넘어온 조각(발끝, 불꽃)을 지운다. 그림 끝에 닿아 있고 몸과 떨어진 아주 작은 덩어리만 지운다.
    static func withoutStrays(_ image: CGImage) -> CGImage {
        let w = image.width, h = image.height
        guard w > 2, h > 2, w * h <= 1_000_000,
              let cg = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                 space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                 bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let pixels = cg.data?.bindMemory(to: UInt8.self, capacity: w * h * 4) else { return image }
        cg.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        var owner = [Int](repeating: -1, count: w * h)
        var blobs: [(members: [Int], atEdge: Bool)] = []
        for start in 0..<(w * h) where owner[start] < 0 && pixels[start * 4 + 3] > 40 {
            var stack = [start], members: [Int] = [], atEdge = false
            owner[start] = blobs.count
            while let i = stack.popLast() {
                members.append(i)
                let x = i % w, y = i / w
                // 줄여 저장할 때 맨 끝 줄이 옅어져 한 칸 안쪽까지 끝으로 본다
                if x <= 1 || y <= 1 || x >= w - 2 || y >= h - 2 { atEdge = true }
                for ny in max(0, y - 1)...min(h - 1, y + 1) {
                    for nx in max(0, x - 1)...min(w - 1, x + 1) {
                        let j = ny * w + nx
                        if owner[j] < 0, pixels[j * 4 + 3] > 40 { owner[j] = blobs.count; stack.append(j) }
                    }
                }
            }
            blobs.append((members, atEdge))
        }
        let total = blobs.reduce(0) { $0 + $1.members.count }
        let strays = blobs.filter { $0.atEdge && $0.members.count * 50 < total }
        guard !strays.isEmpty else { return image }
        for i in strays.flatMap(\.members) {
            let x = i % w, y = i / w
            // 둘레에 옅게 번진 자국까지 지우되 다른 덩어리는 건드리지 않는다
            for ny in max(0, y - 1)...min(h - 1, y + 1) {
                for nx in max(0, x - 1)...min(w - 1, x + 1) where owner[ny * w + nx] < 0 || owner[ny * w + nx] == owner[i] {
                    for c in 0..<4 { pixels[(ny * w + nx) * 4 + c] = 0 }
                }
            }
        }
        return cg.makeImage() ?? image
    }

    /// 왼쪽 달리기 줄이 정말 왼쪽으로 달리는 그림인지. 그 자리에 칼 뽑기 같은 다른 동작을 그려 둔 시트가 있어,
    /// 달리기 줄을 뒤집은 그림보다 그대로 둔 그림에 더 닮았으면 쓰지 않고 달리기를 뒤집어 그린다.
    static func runsLeft(_ folder: URL) -> Bool {
        if let known = leftward[folder] { return known }
        guard let runRow = frames(folder, rows: ["run"])?.frames, let leftRow = frames(folder, rows: ["runLeft"])?.frames,
              SheetLoop.isPair(leftRow.shapes, of: runRow.shapes) else { return false }
        let run = runRow.images, left = leftRow.images
        let plain = run.map { thumbnail($0, mirrored: false) }, mirrored = run.map { thumbnail($0, mirrored: true) }
        func distance(to others: [[UInt8]]) -> Int {
            left.reduce(0) { sum, image in
                let mine = thumbnail(image, mirrored: false)
                return sum + (others.map { zip(mine, $0).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) } }.min() ?? 0)
            }
        }
        let result = distance(to: mirrored) < distance(to: plain)
        leftward[folder] = result
        return result
    }

    /// 그림 영역만 잘라 24×24로 줄인 픽셀.
    private static func thumbnail(_ image: CGImage, mirrored: Bool) -> [UInt8] {
        let side = 24, c = content(of: image), w = CGFloat(image.width), h = CGFloat(image.height)
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        guard let cut = image.cropping(to: CGRect(x: c.minX * w, y: c.minY * h, width: c.width * w, height: c.height * h)) else { return pixels }
        pixels.withUnsafeMutableBytes { buffer in
            guard let cg = CGContext(data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                     space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
            cg.interpolationQuality = .medium
            if mirrored {
                cg.translateBy(x: CGFloat(side), y: 0)
                cg.scaleBy(x: -1, y: 1)
            }
            cg.draw(cut, in: CGRect(x: 0, y: 0, width: side, height: side))
        }
        return pixels
    }

    /// 알파가 있는 픽셀을 감싸는 사각형. 비어 있으면 그림 전체.
    static func content(of image: CGImage) -> CGRect { extent(of: image).box }

    /// 그림 영역과, 칠해진 픽셀이 그림 전체에서 차지하는 비율.
    private static func extent(of image: CGImage) -> (box: CGRect, area: Double) {
        let w = image.width, h = image.height
        guard w > 0, h > 0,
              let cg = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                 space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                 bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let pixels = cg.data?.bindMemory(to: UInt8.self, capacity: w * h * 4)
        else { return (CGRect(x: 0, y: 0, width: 1, height: 1), 1) }
        cg.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        var minX = w, minY = h, maxX = -1, maxY = -1, filled = 0
        // 비트맵 메모리는 첫 줄이 그림의 맨 위다
        for y in 0..<h {
            for x in 0..<w where pixels[(y * w + x) * 4 + 3] > 40 {
                minX = min(minX, x); maxX = max(maxX, x)
                minY = min(minY, y); maxY = max(maxY, y)
                filled += 1
            }
        }
        guard maxX >= minX else { return (CGRect(x: 0, y: 0, width: 1, height: 1), 0) }
        let box = CGRect(x: CGFloat(minX) / CGFloat(w), y: CGFloat(minY) / CGFloat(h),
                      width: CGFloat(maxX - minX + 1) / CGFloat(w), height: CGFloat(maxY - minY + 1) / CGFloat(h))
        return (box, Double(filled) / Double(w * h))
    }

    /// 폴더를 지우거나 다시 받을 때 캐시도 비운다.
    static func forget(_ folder: URL) {
        metas[folder] = nil
        leftward[folder] = nil
        backward[folder] = nil
        for row in rows {
            if let images = cache["\(folder.path)/\(row)"]?.images { ImageEyes.forget(images) }
            cache["\(folder.path)/\(row)"] = nil
            loops["\(folder.path)/\(row)"] = nil
        }
    }
}

/// Petdex 스프라이트 시트(192×208 칸, 8열, 9줄 또는 11줄)에서 서 있기(0줄)·달리기(1줄)·손 흔들기(3줄)·점프(4줄)·슬픔(5줄)·기다리기(6줄)·검토(8줄)를
/// 뽑아 SheetRig 폴더로 쓴다. 줄 구성은 Petdex 저장소의 src/lib/pet-states.ts, 규격 검사는 src/lib/sprite-atlas.ts를 따른다.
enum PetdexAtlas {
    enum ExtractError: LocalizedError {
        case unsupportedSize
        case empty
        case saveFailed

        var errorDescription: String? {
            switch self {
            case .unsupportedSize: return "Petdex 시트 규격이 아닙니다."
            case .empty: return "달리는 프레임을 찾지 못했습니다."
            case .saveFailed: return "프레임을 저장하지 못했습니다."
            }
        }
    }

    /// 자른 결과가 달라지게 고치면 올린다. 받아 둔 펫은 다음에 목록을 받을 때 한 번 다시 자른다.
    static let version = 2
    private static let columns = 8
    private static let cell = (w: 192, h: 208)
    private static let alphaThreshold: UInt8 = 40

    private struct Box {
        var minX: Int, minY: Int, maxX: Int, maxY: Int

        func union(_ other: Box?) -> Box {
            guard let other else { return self }
            return Box(minX: min(minX, other.minX), minY: min(minY, other.minY),
                       maxX: max(maxX, other.maxX), maxY: max(maxY, other.maxY))
        }

        var height: Int { maxY - minY + 1 }
    }

    /// 풀기 전에 크기만 읽어 Petdex 규격(8열, 9줄 또는 11줄, 칸 비율 192:208)인지 본다. 받은 파일이라 크기를 믿지 않는다.
    static func isSupported(_ source: CGImageSource) -> Bool {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = properties[kCGImagePropertyPixelWidth] as? Int,
              let h = properties[kCGImagePropertyPixelHeight] as? Int,
              w > 0, w % columns == 0, w <= columns * cell.w * 2 else { return false }
        return [9, 11].contains { rows in h % rows == 0 && w * rows * cell.h == h * columns * cell.w }
    }

    /// 배경을 지우지 않고 올린 시트. 그린 칸이 모두 같은 색 네모로 채워져 있을 때만 바깥에서 이어진 그 색을 비운다.
    /// 한 칸이라도 아니면 네모난 몸을 가진 펫으로 보고 그대로 둔다. 안쪽의 같은 색은 남는다.
    private static func clearBackground(_ pixels: UnsafeMutablePointer<UInt8>, width: Int, height: Int, cellW: Int, cellH: Int) -> Bool {
        typealias Pixel = UnsafeMutablePointer<UInt8>
        func distance(_ a: Pixel, _ b: (Int, Int, Int)) -> Int { abs(Int(a[0]) - b.0) + abs(Int(a[1]) - b.1) + abs(Int(a[2]) - b.2) }
        var painted: [(left: Int, top: Int)] = []
        var key: (Int, Int, Int)?
        for top in stride(from: 0, to: height - cellH + 1, by: cellH) {
            for left in stride(from: 0, to: width - cellW + 1, by: cellW) {
                var box: Box?
                for y in 0..<cellH {
                    for x in 0..<cellW where pixels[((top + y) * width + left + x) * 4 + 3] > alphaThreshold {
                        box = Box(minX: x, minY: y, maxX: x, maxY: y).union(box)
                    }
                }
                guard let box else { continue }
                // 테두리는 번져 있을 수 있어 조금 안쪽을 본다
                let inset = 3
                guard box.maxX - box.minX > inset * 4, box.height > inset * 4 else { return false }
                for (x, y) in [(box.minX + inset, box.minY + inset), (box.maxX - inset, box.minY + inset),
                               (box.minX + inset, box.maxY - inset), (box.maxX - inset, box.maxY - inset)] {
                    let p = pixels + ((top + y) * width + left + x) * 4
                    let wanted = key ?? (Int(p[0]), Int(p[1]), Int(p[2]))
                    key = wanted
                    guard p[3] >= 250, distance(p, wanted) < 36 else { return false }
                }
                painted.append((left, top))
            }
        }
        guard let key else { return false }
        for (left, top) in painted {
            var visited = [Bool](repeating: false, count: cellW * cellH)
            var stack: [Int] = []
            for x in 0..<cellW { stack += [x, (cellH - 1) * cellW + x] }
            for y in 0..<cellH { stack += [y * cellW, y * cellW + cellW - 1] }
            while let index = stack.popLast() {
                guard !visited[index] else { continue }
                visited[index] = true
                let x = index % cellW, y = index / cellW
                let p = pixels + ((top + y) * width + left + x) * 4
                guard p[3] < 250 || distance(p, key) < 36 else { continue }
                p[0] = 0; p[1] = 0; p[2] = 0; p[3] = 0
                if x > 0 { stack.append(index - 1) }
                if x < cellW - 1 { stack.append(index + 1) }
                if y > 0 { stack.append(index - cellW) }
                if y < cellH - 1 { stack.append(index + cellW) }
            }
        }
        return true
    }

    static func extract(from source: CGImageSource, to folder: URL) throws {
        guard isSupported(source), var sheet = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw ExtractError.unsupportedSize
        }
        let W = sheet.width, H = sheet.height
        let cellW = W / columns, cellH = cellW * cell.h / cell.w
        guard let context = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let pixels = context.data?.bindMemory(to: UInt8.self, capacity: W * H * 4)
        else { throw ExtractError.saveFailed }
        context.draw(sheet, in: CGRect(x: 0, y: 0, width: W, height: H))

        if clearBackground(pixels, width: W, height: H, cellW: cellW, cellH: cellH), let cleared = context.makeImage() { sheet = cleared }

        // 비트맵 메모리는 첫 줄이 그림의 맨 위다
        var inked: [Int: Int] = [:]
        func box(row: Int, column: Int) -> Box? {
            var found: Box?
            for y in row * cellH ..< min((row + 1) * cellH, H) {
                for x in column * cellW ..< min((column + 1) * cellW, W) where pixels[(y * W + x) * 4 + 3] > alphaThreshold {
                    found = Box(minX: x - column * cellW, minY: y - row * cellH,
                                maxX: x - column * cellW, maxY: y - row * cellH).union(found)
                    inked[row, default: 0] += 1
                }
            }
            return found
        }
        func scan(_ row: Int) -> (columns: [Int], box: Box?) {
            guard (row + 1) * cellH <= H else { return ([], nil) }
            var used: [Int] = []
            var total: Box?
            for column in 0..<columns {
                guard let b = box(row: row, column: column) else { continue }
                used.append(column)
                total = b.union(total)
            }
            return (used, total)
        }

        // 달리기 줄이 비었으면 제자리 달리기(7줄), 그것도 없으면 왼쪽 달리기(2줄)를 뒤집어 쓴다
        var sources: [String: (row: Int, mirrored: Bool)] = ["idle": (0, false), "sad": (5, false), "wait": (6, false),
                                                             "wave": (3, false), "jump": (4, false), "review": (8, false)]
        var scanned: [String: (columns: [Int], box: Box?)] = [:]
        for name in ["idle", "sad", "wait", "wave", "jump", "review"] { scanned[name] = scan(sources[name]!.row) }
        for (row, mirrored) in [(1, false), (7, false), (2, true)] {
            let result = scan(row)
            if result.box != nil {
                sources["run"] = (row, mirrored)
                scanned["run"] = result
                break
            }
        }
        guard var runBox = scanned["run"]?.box else { throw ExtractError.empty }
        // 오른쪽 달리기(1줄)가 있으면 왼쪽 달리기(2줄)도 쓴다. 시트에 따라 2줄에 다른 자세(웅크리기 등)를 그려 둔 것이 있어
        // 칸 수와 키·폭이 달리기와 비슷할 때만 쓴다 (2026-11-12 시트 6장 비교: 징크스·도라에몽은 왼쪽 달리기, 기유는 웅크린 자세)
        if sources["run"]! == (1, false) {
            let left = scan(2)
            if let box = left.box, left.columns.count >= 4,
               Double(box.height) >= Double(runBox.height) * 0.85,
               (0.7...1.4).contains(Double(box.maxX - box.minX + 1) / Double(runBox.maxX - runBox.minX + 1)) {
                sources["runLeft"] = (2, false)
                scanned["runLeft"] = left
            }
        }
        if sources["run"]!.mirrored {
            runBox = Box(minX: cellW - 1 - runBox.maxX, minY: runBox.minY, maxX: cellW - 1 - runBox.minX, maxY: runBox.maxY)
        }
        let idleBox = scanned["idle"]?.box
        let shared = runBox.union(idleBox)
        // 줄마다 그린 크기가 다른 시트(달리기만 작게 그린 것 등)는 줄마다 따로 잘라 같은 키로 맞춘다
        let perRow = idleBox.map { Double(runBox.height) < Double($0.height) * 0.8 } ?? false

        func padded(_ b: Box) -> CGRect {
            let x0 = max(b.minX - 2, 0), y0 = max(b.minY - 2, 0)
            let x1 = min(b.maxX + 2, cellW - 1), y1 = min(b.maxY + 2, cellH - 1)
            return CGRect(x: x0, y: y0, width: x1 - x0 + 1, height: y1 - y0 + 1)
        }
        let base = padded(shared)
        // 키로만 맞추면 달리거나 웅크려 낮아진 몸이 선 키만큼 부푼다. 칠한 넓이가 서 있을 때와 비슷해지는 배율을 쓰되 칸은 넘지 않는다
        func zoom(_ name: String, _ r: CGRect, frameH: Int) -> CGFloat {
            let full = CGFloat(frameH) / r.height
            func ink(_ name: String) -> CGFloat {
                guard let row = sources[name]?.row, let count = scanned[name]?.columns.count, count > 0 else { return 0 }
                return CGFloat(inked[row] ?? 0) / CGFloat(count)
            }
            guard let idleBox, ink("idle") > 0, ink(name) > 0 else { return full }
            let standing = CGFloat(frameH) / padded(idleBox).height
            return min(full, max(standing, standing * (ink("idle") / ink(name)).squareRoot()))
        }
        // 프레임 높이는 내 러너와 같은 기준으로 줄여 메모리를 아낀다
        let frameH = min(CustomRunnerStore.maxFrameHeight, Int(base.height))
        let s = CGFloat(frameH) / base.height
        var frameW = Int((base.width * s).rounded(.up))
        // 줄별로 자를 영역(칸 좌표)과 출력 크기
        var crops: [String: (source: CGRect, size: CGSize)] = [:]
        var rects: [String: [Int]] = [:]
        for name in SheetFrames.rows {
            let rowBox = name == "run" ? runBox : scanned[name]?.box
            if perRow, let rowBox {
                let r = padded(rowBox)
                let k = zoom(name, r, frameH: frameH)
                crops[name] = (r, CGSize(width: r.width * k, height: r.height * k))
                frameW = max(frameW, Int((r.width * k).rounded(.up)))
            } else if !perRow, ["runLeft", "sad", "wait", "wave", "jump", "review"].contains(name), let rowBox {
                // 서 있기·달리기보다 넓게 그린 줄(누운 자세, 머리 위 표시, 든 손)은 칸을 넓히되 배율은 그대로 둔다
                let r = padded(shared.union(rowBox))
                crops[name] = (r, CGSize(width: (r.width * s).rounded(.up), height: (r.height * s).rounded(.up)))
                if r != base {
                    rects[name] = [Int(((r.minX - base.minX) * s).rounded()), Int(((r.minY - base.minY) * s).rounded()),
                                   Int((r.width * s).rounded(.up)), Int((r.height * s).rounded(.up))]
                }
            } else {
                crops[name] = (base, CGSize(width: base.width * s, height: CGFloat(frameH)))
            }
        }

        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var counts: [String: Int] = [:]
        for name in SheetFrames.rows {
            guard let source = sources[name], let crop = crops[name] else { continue }
            let canvas = rects[name] == nil ? CGSize(width: frameW, height: frameH) : crop.size
            // 칸 하나를 못 잘라도 파일 번호와 프레임 수가 어긋나지 않게 저장한 수로 센다
            var saved = 0
            for column in scanned[name]?.columns ?? [] {
                // 뒤집어 쓰는 줄은 칸 안의 영역도 좌우로 뒤집어 잘라야 같은 자리가 나온다
                var area = crop.source
                if source.mirrored { area.origin.x = CGFloat(cellW) - area.maxX }
                guard let cell = sheet.cropping(to: area.offsetBy(dx: CGFloat(column * cellW), dy: CGFloat(source.row * cellH))),
                      let out = CGContext(data: nil, width: Int(canvas.width), height: Int(canvas.height), bitsPerComponent: 8,
                                          bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
                else { continue }
                out.interpolationQuality = .high
                // 아래끝 가운데에 맞춘다
                let target = CGRect(x: (canvas.width - crop.size.width) / 2, y: 0, width: crop.size.width, height: crop.size.height)
                if source.mirrored {
                    out.translateBy(x: canvas.width, y: 0)
                    out.scaleBy(x: -1, y: 1)
                }
                out.draw(cell, in: target)
                guard let image = out.makeImage(),
                      let destination = CGImageDestinationCreateWithURL(
                          folder.appendingPathComponent("\(name)_\(saved).png") as CFURL, UTType.png.identifier as CFString, 1, nil)
                else { throw ExtractError.saveFailed }
                CGImageDestinationAddImage(destination, image, nil)
                guard CGImageDestinationFinalize(destination) else { throw ExtractError.saveFailed }
                saved += 1
                counts[name] = saved
            }
        }
        // 줄이 빈 시트도 본 것으로 남겨 다시 받지 않게 한다
        counts["jump"] = counts["jump"] ?? 0
        counts["review"] = counts["review"] ?? 0
        counts["runLeft"] = counts["runLeft"] ?? 0
        let meta = SheetFrames.Meta(w: frameW, h: frameH, counts: counts, rects: rects.isEmpty ? nil : rects, version: version)
        try JSONEncoder().encode(meta).write(to: folder.appendingPathComponent("frames.json"))
    }
}
