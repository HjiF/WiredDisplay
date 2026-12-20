/// Video-range YCbCr decode constants for the iPad Metal shader (CR-007).
///
/// 8-bit planes are read as `r8Unorm` (code / 255). The 10-bit biplanar formats
/// keep each 10-bit code in the high bits of 16, read as `r16Unorm`
/// (code × 64 / 65535). Using the 8-bit constants for 10-bit made white about
/// 0.99 instead of 1.
public struct VideoRangeCoefficients: Equatable, Sendable {
    /// Normalized luma black level (16 or 64 codes).
    public let lumaOffset: Float
    /// Multiplier that maps luma black...white (219 or 876 codes) to 0...1.
    public let lumaScale: Float
    /// Normalized chroma zero (128 or 512 codes).
    public let chromaOffset: Float
    /// Multiplier that maps the chroma excursion (224 or 896 codes) to -0.5...0.5.
    public let chromaScale: Float

    public static func forTenBit(_ tenBit: Bool) -> Self {
        if tenBit {
            let unit: Float = 64 / 65535 // one 10-bit code as r16Unorm
            return Self(lumaOffset: 64 * unit, lumaScale: 1 / (876 * unit),
                        chromaOffset: 512 * unit, chromaScale: 1 / (896 * unit))
        }
        return Self(lumaOffset: 16 / 255, lumaScale: 255 / 219, chromaOffset: 128 / 255, chromaScale: 255 / 224)
    }

    /// Normalized luma white level.
    public var lumaWhite: Float { lumaOffset + 1 / lumaScale }

    /// (lumaOffset, lumaScale, chromaOffset, chromaScale) for the shader.
    public var packed: SIMD4<Float> { SIMD4(lumaOffset, lumaScale, chromaOffset, chromaScale) }
}
