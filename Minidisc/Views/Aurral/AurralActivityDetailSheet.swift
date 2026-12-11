import SwiftUI

struct AurralActivityDetailSheet: View {
    let item: AurralActivityItem
    let pendingID: String?
    let error: String?
    let resolve: (AurralActivityJob, AurralActivityJob.Action) -> Void

    var body: some View {
        ActivityDetailSheetContent(title: item.title) {
            if !item.subtitle.isEmpty { Text(verbatim: item.subtitle) }
        } content: {
            if let error {
                ActivityStatusBanner(title: Text("Error"), messages: [error])
            }
            ForEach(item.jobs) { job in
                VStack(alignment: .leading, spacing: MinidiscSpacing.m) {
                    if case .album = item.id, job.trackName != item.title {
                        Text(verbatim: job.trackName).font(.minidiscCellTitle)
                    }
                    ActivityStatusBanner(
                        title: job.issue == .review ? Text("Needs review", tableName: "Aurral") : Text("Missing", tableName: "Aurral"),
                        messages: [job.error].compactMap { $0 }.filter { !$0.isEmpty }
                    )
                    if pendingID == job.id {
                        ProgressView().frame(maxWidth: .infinity)
                    } else {
                        actions(for: job)
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func actions(for job: AurralActivityJob) -> some View {
        HStack(spacing: MinidiscSpacing.m) {
            if job.issue == .review {
                Button(role: .destructive) { resolve(job, .deny) } label: {
                    actionLabel("Reject", icon: "xmark")
                }
                .tint(.red)
                Button { resolve(job, .approve) } label: {
                    actionLabel("Approve", icon: "checkmark")
                }
                .tint(.minidiscAccent)
            } else {
                Button { resolve(job, .search) } label: {
                    actionLabel("Search again", icon: "arrow.clockwise")
                }
                .tint(.minidiscAccent)
            }
        }
        .buttonStyle(.bordered)
        .disabled(pendingID != nil)
    }

    private func actionLabel(_ title: LocalizedStringKey, icon: String) -> some View {
        Label { Text(title, tableName: "Aurral") } icon: { Image(systemName: icon) }
            .frame(maxWidth: .infinity)
            .padding(.vertical, MinidiscSpacing.s)
    }
}
