import FoundationCore
import FoundationMedia
import SwiftUI

struct MessageHelpSheet: View {
  let model: AppModel
  let help: HumanHelp
  @State private var grant: JSONValue?

  var body: some View {
    if help.purpose == "sharing" {
      SharingViewer(model: model, target: help.target, mode: help.mode)
    } else if let grant {
      AssistanceViewer(
        model: model, grant: grant, provider: help.provider, helpMessageID: help.id,
        autoConnect: true)
    } else {
      HumanHelpReview(model: model, help: help) { _, selected in grant = selected }
        .frame(minWidth: 560, idealWidth: 650, minHeight: 470)
    }
  }
}
