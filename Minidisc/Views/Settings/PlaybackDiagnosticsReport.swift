import SwiftUI
import UIKit

struct PlaybackDiagnosticsReport: View {
    let export: DiagnosticsExport
    @State private var report: String?
    @State private var copied = false
    @State private var findRequest = 0

    var body: some View {
        if let report {
            VStack(spacing: 0) {
                HStack(spacing: 4) {
                    Button {
                        PlatformPasteboard.copy(report)
                        copied = true
                    } label: {
                        if copied {
                            Label("Report copied", systemImage: "checkmark")
                        } else {
                            Label("Copy Report", systemImage: "doc.on.doc")
                        }
                    }
                    .task(id: copied) {
                        guard copied else { return }
                        try? await Task.sleep(for: .seconds(2))
                        if !Task.isCancelled { copied = false }
                    }
                    Spacer()
                    Button { findRequest += 1 } label: {
                        Label("Search", systemImage: "magnifyingglass")
                            .labelStyle(.iconOnly)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    ShareLink(item: report, preview: SharePreview("Playback Diagnostics")) {
                        Label("Share Diagnostics", systemImage: "square.and.arrow.up")
                            .labelStyle(.iconOnly)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                }
                .font(.subheadline.weight(.medium))
                .padding(.leading, 20)
                .padding(.trailing, 8)
                .frame(minHeight: 44)
                Divider()
                ReportTextView(report: report, findRequest: findRequest)
            }
        } else {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .task {
                    guard let text = try? await export.text(), !Task.isCancelled else { return }
                    report = text
                }
        }
    }
}

/// Each refresh creates a new snapshot. Never reset the selection or scroll position
/// when SwiftUI redraws the actions above the report.
private struct ReportTextView: UIViewRepresentable {
    let report: String
    let findRequest: Int

    final class Coordinator {
        var lastFindRequest = 0
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.isEditable = false
        view.isSelectable = true
        view.isFindInteractionEnabled = true
        view.accessibilityIdentifier = "diagnostics.report.text"
        view.font = UIFontMetrics(forTextStyle: .footnote).scaledFont(for: .monospacedSystemFont(ofSize: 13, weight: .regular))
        view.adjustsFontForContentSizeCategory = true
        view.textColor = .label
        view.backgroundColor = .secondarySystemGroupedBackground
        view.textContainerInset = UIEdgeInsets(top: 14, left: 12, bottom: 20, right: 12)
        view.text = report
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        guard context.coordinator.lastFindRequest != findRequest else { return }
        context.coordinator.lastFindRequest = findRequest
        view.findInteraction?.presentFindNavigator(showingReplace: false)
    }
}
