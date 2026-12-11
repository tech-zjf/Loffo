import Foundation
import LoffoDomain
import Testing

@testable import LoffoFeatures

extension WorkspaceModel {
    /// Model-level tests stand in for the native renderer. Window tests exercise the real draw callback.
    var canReviewAfterUnifiedDraw: Bool {
        if !sideBySideEnabled, let id = presentation?.id {
            columnDisplayChanged(nil, owner: id, presentation: id)
        }
        return canReview
    }
}
