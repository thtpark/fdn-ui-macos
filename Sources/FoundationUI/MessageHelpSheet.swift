import FoundationCore
import FoundationMedia
import SwiftUI

struct MessageHelpSheet: View {
  let model: AppModel
  let help: HumanHelp
  @State private var grant: JSONValue?

  var body: some View {
    if help.purpose == "sharing" {
      Color.clear.frame(width: 1, height: 1)
        .onAppear {
          let target = help.target
          let mode = help.mode
          model.humanHelp = nil
          SharingWindowPresenter.shared.present(model: model, target: target, mode: mode)
        }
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
