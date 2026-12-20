import Foundation
import PurloryFoundation

/// Verified bytes for exactly one project. Resolving a reference never touches disk.
public struct ProjectAssetCatalog: Sendable, Equatable {
    public let projectID: WritingProjectID
    private let assets: [String: Data]

    init(projectID: WritingProjectID, verifiedAssets: [String: Data]) {
        self.projectID = projectID
        assets = verifiedAssets
    }

    public func data(for reference: String) -> Data? {
        guard (try? ProjectPaths.validateRelative(reference)) != nil else { return nil }
        return assets[reference]
    }
}
