import Foundation

enum DiskSpace {
    /// `path`가 있는 볼륨의 빈 공간(바이트). 지울 수 있는 캐시까지 센 값이 0으로 오는 볼륨이 있어 그때는 보통 값을 쓴다. 모르면 nil.
    static func free(at path: String) -> Int64? {
        let values = try? URL(fileURLWithPath: path)
            .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        if let important = values?.volumeAvailableCapacityForImportantUsage, important > 0 { return important }
        return values?.volumeAvailableCapacity.map(Int64.init)
    }
}
