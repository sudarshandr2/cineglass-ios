import Foundation

/// A single downloadable file resolved from a Hugging Face repository tree.
struct HuggingFaceFile: Sendable, Equatable {
    /// Full repository-relative path, e.g. `depthpro2-s_w4.mlpackage/Manifest.json`.
    let path: String
    /// Path relative to the requested package directory, e.g. `Manifest.json` or
    /// `Data/com.apple.CoreML/weights/weight.bin`.
    let relativePath: String
    /// Size in bytes (`0` when the Hub omitted it).
    let size: Int64
    /// SHA-256 digest from Git LFS metadata (64 lowercase hex characters), when reported.
    let sha256: String?
    /// Direct download URL (`https://huggingface.co/<repo>/resolve/<revision>/<path>`).
    let downloadURL: URL
}
