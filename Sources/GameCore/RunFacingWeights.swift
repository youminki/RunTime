import Foundation

// scripts/train-facing.swift가 만든 파일이라 손으로 고치지 않는다.
extension RunFacing {
    static let weights: [Float] = {
        let packed = Data(base64Encoded: packedWeights, options: .ignoreUnknownCharacters) ?? Data()
        return packed.map { Float(Int8(bitPattern: $0)) * 0.0020307493 }
    }()

    private static let packedWeights = """
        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
        """
}
