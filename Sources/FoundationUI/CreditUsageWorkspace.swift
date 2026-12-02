import FoundationCore
import FoundationMedia
import SwiftUI

struct CreditUsageWorkspace: View {
  @Bindable var model: AppModel

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 22) {
        PageHeading(title: "Credit usage") {
          Button("Agents") { model.section = .agents }
        }
        FounderCreditUsageExplorer(model: model) { agentID, basis in
          model.editor = EditorRequest(.usageReset, target: agentID, basis: basis)
        }
      }
      .padding(32)
      .frame(maxWidth: 1350, alignment: .leading)
      .frame(maxWidth: .infinity)
    }
    .task(id: model.connected) {
      model.activeQueries = [ReadQuery(.agents)]
      await model.load(ReadQuery(.agents))
    }
  }
}
