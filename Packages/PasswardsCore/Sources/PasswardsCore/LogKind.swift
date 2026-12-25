import Foundation

extension Error {
    /// What kind of error it is, for a public log entry. Its full text can quote a file's
    /// name or other contents, so log that only as private.
    public var kindForLog: String {
        let error = self as NSError
        return "\(error.domain) \(error.code)"
    }
}
