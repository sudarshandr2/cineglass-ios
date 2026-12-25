import Foundation

/// Errors raised while decoding or resolving a Hugging Face repository tree.
enum HuggingFaceTreeError: Error, LocalizedError, Equatable {
    case invalidJSON
    case emptyTree(String)
    case unsafePath(String)
    case missingFile(String)

    var errorDescription: String? {
        switch self {
        case .invalidJSON:
            "The Hugging Face tree response was not valid JSON."
        case .emptyTree(let directory):
            "Hugging Face listed no files under \(directory)."
        case .unsafePath(let path):
            "Hugging Face returned an unsafe file path: \(path)."
        case .missingFile(let name):
            "The Hugging Face tree did not list \(name)."
        }
    }
}
