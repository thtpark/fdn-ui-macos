import FoundationCore
import FoundationMedia
import SwiftUI

struct FoundationHistorySheet: View {
  let model: AppModel
  let updates: FoundationUpdates
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    VStack(spacing: 0) {
      Text("Version history").font(.title2.weight(.semibold))
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20).padding(.top, 18)
      VersionHistoryBrowser(
        model: model, running: updates.runningVersion, available: updates.snapshot?.latestVersion)
      Divider()
      HStack {
        Link(
          "Published release notes",
          destination: URL(string: "https://github.com/thtpark/fdn/releases")!
        )
        .font(.callout)
        Spacer()
        Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
      }
      .controlSize(.large).padding(.horizontal, 20).padding(.vertical, 14)
    }
    .frame(width: 564, height: 514)
    .background(Color.workspaceCanvas)
  }
}
