import Foundation

/// One entry returned by the public Hugging Face Hub tree API
/// (`/api/models/<repo>/tree/<revision>/<path>?recursive=true`).
struct HuggingFaceTreeEntry: Sendable, Equatable, Codable {
    /// Git LFS metadata reported for large files (the `oid` is the file's SHA-256).
    struct LFS: Sendable, Equatable, Codable {
        let oid: String?
        let size: Int64?
        let pointerSize: Int?
    }

    /// `"file"` or `"directory"`.
    let type: String
    /// Repository-relative path (for example `depthpro2-s_w4.mlpackage/Manifest.json`).
    let path: String
    /// File size in bytes (`0` / `nil` for directories).
    let size: Int64?
    /// Git object id (SHA-1 blob id for regular files, SHA-256 for LFS pointers).
    let oid: String?
    /// LFS metadata when the file is stored in Git LFS.
    let lfs: LFS?
}
