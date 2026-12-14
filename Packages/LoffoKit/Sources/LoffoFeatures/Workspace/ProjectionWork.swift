import Foundation
import LoffoDomain
import LoffoProcessing

/// Keep the shared CPU reservation until detached work has actually exited, including on cancellation.
struct ProjectionWork: Sendable {
    let admission: WorkAdmission

    func run<T: Sendable>(bytes: Int, operation: @escaping @Sendable () throws -> T) async throws -> T {
        try await admission.run(bytes: bytes, operation: operation)
    }
}
