import SwiftUI
import OSLog

struct FreshReleaseDetailView: View {
    let release: AlbumRecommendation
    let providers: [ExternalReleaseProvider]

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .long
        f.timeStyle = .none
        return f
    }()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: MinidiscSpacing.l) {
                Color.clear
                    .aspectRatio(1, contentMode: .fit)
                    .overlay {
                        ExternalCoverView(url: release.coverArtURL) {
                            Color.secondary.opacity(0.2)
                        }
                    }
                    .minidiscCoverStyle(cornerRadius: MinidiscCornerRadius.large)
                    .frame(maxWidth: 280)
                    .frame(maxWidth: .infinity, alignment: .center)

                VStack(alignment: .leading, spacing: MinidiscSpacing.s) {
                    Text(release.title)
                        .font(.title2.bold())

                    Text(release.artistName)
                        .font(.minidiscCellTitle)
                        .foregroundStyle(.secondary)

                    if let date = release.releaseDate {
                        Text(Self.dateFormatter.string(from: date))
                            .font(.minidiscCaption)
                            .foregroundStyle(.secondary)
                    }
                }

                RecommendationLinks(target: .release(release), providers: providers)
            }
            .padding(MinidiscSpacing.l)
        }
        .navigationTitle(release.title)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            for provider in providers {
                if provider.buildURL(artistName: release.artistName, albumTitle: release.title) == nil {
                    Logger.integrations.warning("buildURL returned nil for provider '\(provider.name, privacy: .public)'")
                }
            }
        }
    }
}
