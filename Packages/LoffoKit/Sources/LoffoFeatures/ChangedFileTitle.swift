import Foundation
import LoffoDesignSystem
import SwiftUI

enum ChangedFileRowLabel {
    static func filename(for path: String) -> String {
        (path as NSString).lastPathComponent
    }
}

struct ChangedFileTitle: View {
    let path: String

    var body: some View {
        Text(verbatim: ChangedFileRowLabel.filename(for: path))
            .font(LoffoTypography.listRow)
            .lineLimit(1)
            .truncationMode(.middle)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
