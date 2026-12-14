import SwiftUI
import AppKit
import QuartzCore

/// Update states share the app's orbit dots; the surrounding status owns
/// accessibility and the existing24pt icon slot remains fixed.
struct UpdateActivityIndicator: View {
    var body: some View { ElephantoOrbitActivity() }
}

struct UpdateActivityStatus: View {
    let title: String
    var body: some View {
        HStack(spacing: 10) {
            UpdateActivityIndicator().frame(width: 24, height: 24).accessibilityHidden(true)
            Text(title).font(.callout).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
    }
}


