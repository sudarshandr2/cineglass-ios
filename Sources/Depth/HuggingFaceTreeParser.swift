import Foundation

/// Pure parser/resolver for the public Hugging Face Hub tree API used by the 1-tap Depth Pro 2
/// installer. No network access happens here, so every rule is unit-testable on Windows and in
/// the iOS Simulator.
enum HuggingFaceTreeParser {
    /// Canonical origin for the public Hub.
    static let defaultBaseURLString = "https://huggingface.co"

    // MARK: - Decoding

    /// Decodes the JSON array returned by `/api/models/<repo>/tree/<revision>/<path>?recursive=true`.
    static func parse(_ data: Data) throws -> [HuggingFaceTreeEntry] {
        guard !data.isEmpty else { throw HuggingFaceTreeError.invalidJSON }
        do {
            return try JSONDecoder().decode([HuggingFaceTreeEntry].self, from: data)
        } catch {
            throw HuggingFaceTreeError.invalidJSON
        }
    }

    // MARK: - File resolution

    /// Resolves every regular file under `directory` into a downloadable `HuggingFaceFile`.
    ///
    /// Directory entries are skipped, paths that could escape the staging folder are rejected,
    /// and the result is sorted by `relativePath` for deterministic progress totals and downloads.
    static func files(
        in entries: [HuggingFaceTreeEntry],
        under directory: String,
        repositoryID: String,
        revision: String = "main",
        baseURL: URL? = nil
    ) throws -> [HuggingFaceFile] {
        let normalizedDirectory = directory.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard isSafeRelativePath(normalizedDirectory) else {
            throw HuggingFaceTreeError.unsafePath(directory)
        }
        let prefix = normalizedDirectory + "/"
        var resolved: [HuggingFaceFile] = []
        for entry in entries {
            guard entry.type == "file" else { continue }
            guard isSafeRelativePath(entry.path) else {
                throw HuggingFaceTreeError.unsafePath(entry.path)
            }
            guard entry.path.hasPrefix(prefix) else { continue }
            let relativePath = String(entry.path.dropFirst(prefix.count))
            guard isSafeRelativePath(relativePath) else {
                throw HuggingFaceTreeError.unsafePath(entry.path)
            }
            guard let downloadURL = resolveURL(
                repositoryID: repositoryID,
                revision: revision,
                path: entry.path,
                baseURL: baseURL
            ) else {
                throw HuggingFaceTreeError.unsafePath(entry.path)
            }
            let size = max(entry.size ?? entry.lfs?.size ?? 0, 0)
            resolved.append(
                HuggingFaceFile(
                    path: entry.path,
                    relativePath: relativePath,
                    size: size,
                    sha256: lfsSHA256(for: entry),
                    downloadURL: downloadURL
                )
            )
        }
        guard !resolved.isEmpty else {
            throw HuggingFaceTreeError.emptyTree(normalizedDirectory)
        }
        return resolved.sorted { $0.relativePath < $1.relativePath }
    }

    /// Sum of all file sizes in bytes.
    static func totalBytes(_ files: [HuggingFaceFile]) -> Int64 {
        files.reduce(Int64(0)) { $0 + max($1.size, 0) }
    }

    /// `true` when the resolved roster contains the package's `Manifest.json`.
    static func containsManifest(_ files: [HuggingFaceFile]) -> Bool {
        files.contains { $0.relativePath == "Manifest.json" }
    }

    /// `true` when a Git LFS pointer carries a 64-hex SHA-256 digest (non-LFS git `oid`s are
    /// SHA-1 blob ids and are intentionally ignored).
    static func lfsSHA256(for entry: HuggingFaceTreeEntry) -> String? {
        guard let oid = entry.lfs?.oid?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              isHexDigest64(oid) else {
            return nil
        }
        return oid
    }

    /// `true` when `digest` is exactly 64 hexadecimal characters.
    static func isHexDigest64(_ digest: String) -> Bool {
        digest.count == 64 && digest.allSatisfy(\.isHexDigit)
    }

    // MARK: - URL building

    /// Builds `<base>/<repo>/resolve/<revision>/<path>` with each path segment percent-encoded.
    static func resolveURL(
        repositoryID: String,
        revision: String = "main",
        path: String,
        baseURL: URL? = nil
    ) -> URL? {
        guard let base = baseURL ?? URL(string: defaultBaseURLString),
              var components = URLComponents(url: base, resolvingAgainstBaseURL: false) else {
            return nil
        }
        let encodedRepository = encodePath(repositoryID)
        let encodedRevision = encodeSegment(revision)
        let encodedPath = encodePath(path)
        guard !encodedRepository.isEmpty, !encodedRevision.isEmpty, !encodedPath.isEmpty else {
            return nil
        }
        let basePath = components.percentEncodedPath
        let prefix = basePath.hasSuffix("/") ? String(basePath.dropLast()) : basePath
        components.percentEncodedPath = prefix + "/" + encodedRepository + "/resolve/" + encodedRevision + "/" + encodedPath
        return components.url
    }

    /// `true` when `path` is a safe forward-slash relative path (no empty, `.`, `..`, drive, or
    /// backslash components).
    static func isSafeRelativePath(_ path: String) -> Bool {
        guard !path.isEmpty, !path.hasPrefix("/"), !path.hasSuffix("/") else { return false }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !parts.isEmpty else { return false }
        for part in parts {
            let segment = String(part)
            if segment.isEmpty || segment == "." || segment == ".." { return false }
            if segment.contains("\\") || segment.contains("\0") || segment.contains(":") { return false }
        }
        return true
    }

    private static func encodePath(_ path: String) -> String {
        path.split(separator: "/", omittingEmptySubsequences: true)
            .map { encodeSegment(String($0)) }
            .joined(separator: "/")
    }

    private static func encodeSegment(_ segment: String) -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/")
        return segment.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
    }
}
