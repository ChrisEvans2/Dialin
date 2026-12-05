import FocusCore
import Foundation

/// The transport checks the destination again immediately before starting a camera upload.
@MainActor public final class CameraUploadConsent {
    public private(set) var endpoint: URL?
    public private(set) var authorized = false
    private var privacy = TextPrivacy.standard
    private var transfers: [UUID: Task<(Data, URLResponse), Error>] = [:]
    public var onActivity: ((String?) -> Void)?
    public nonisolated init() {}

    public func configure(endpoint: URL?, privacy: TextPrivacy) {
        if self.endpoint != endpoint || privacy == .local { revoke() }
        self.endpoint = endpoint
        self.privacy = privacy
    }

    public func setAuthorized(_ enabled: Bool, for target: URL) {
        guard enabled else { revoke(); return }
        authorized = privacy != .local && target == endpoint
        if !authorized { revoke() }
    }

    private func revoke() {
        authorized = false
        let active = transfers.values
        transfers.removeAll()
        for task in active { task.cancel() }
        if !active.isEmpty { onActivity?(nil) }
    }

    func send(_ request: URLRequest, via session: URLSession) async throws -> (Data, URLResponse) {
        try Task.checkCancellation()
        guard authorized, privacy != .local, let endpoint, endpoint == request.url else { throw CancellationError() }
        let id = UUID()
        let transfer = Task {
            try Task.checkCancellation()
            return try await session.data(for: request)
        }
        transfers[id] = transfer
        if transfers.count == 1 { onActivity?(endpoint.host) }
        defer {
            if transfers.removeValue(forKey: id) != nil && transfers.isEmpty { onActivity?(nil) }
        }
        let result = try await withTaskCancellationHandler(operation: { try await transfer.value }, onCancel: { transfer.cancel() })
        try Task.checkCancellation()
        guard authorized, transfers[id] != nil else { throw CancellationError() }
        return result
    }
}
