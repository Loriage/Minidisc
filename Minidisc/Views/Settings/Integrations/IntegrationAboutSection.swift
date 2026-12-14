import SwiftUI

struct IntegrationAboutSection: View {
    let title: Text
    let summary: Text
    let linkLabel: Text
    let url: URL

    var body: some View {
        Section {
            summary
                .font(.footnote)
                .foregroundStyle(.secondary)
            Button {
                ExternalLinkOpener.open(url)
            } label: {
                linkLabel
            }
            .buttonStyle(.plain)
            .foregroundStyle(Color.accentColor)
            .font(.footnote)
        } header: {
            title
        }
    }
}
