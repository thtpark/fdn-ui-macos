import FoundationCore
import SwiftUI

/// The selected worker is captured at confirmation. Only Foundation may choose a recovery action.
public struct RecoverAgentButton: View {
  @Bindable private var model: AppModel
  private let agentID: String
  private let controlsEnabled: Bool
  private let onSubmitted: (() -> Void)?
  @Environment(\.scenePhase) private var scenePhase
  @State private var confirming: String?

  public init(
    model: AppModel, agentID: String, controlsEnabled: Bool = true,
    onSubmitted: (() -> Void)? = nil
  ) {
    self.model = model
    self.agentID = agentID
    self.controlsEnabled = controlsEnabled
    self.onSubmitted = onSubmitted
  }

  private var available: Bool {
    controlsEnabled && scenePhase == .active && model.founderAgentControlsAvailable
      && model.supportsAgentRecovery && !model.recoveryPending(for: agentID)
  }

  public var body: some View {
    if model.actor?.founder == true, model.actor?.id != agentID {
      let target = model.resource(ReadQuery(.agent, id: agentID)).value
        ?? model.agents.first { $0.id == agentID }
      let paused = target?["mode"]?.string == "manual"
      if target?["founder"]?.boolean != true && target?["active"]?.boolean != false {
        Button("Recover Agent", systemImage: "arrow.clockwise.circle") {
          confirming = agentID
        }
        .disabled(!available || paused)
        .accessibilityIdentifier("recover-agent-work")
        .confirmationDialog(
          "Recover \(model.name(for: agentID))?",
          isPresented: Binding(get: { confirming == agentID }, set: { if !$0 { confirming = nil } }),
          titleVisibility: .visible,
          presenting: confirming
        ) { selected in
          Button("Recover Agent", role: .destructive) {
            guard selected == agentID, available, !paused else { return }
            Task {
              do {
                _ = try await model.perform(.recoverAgent(selected), notifyOnSuccess: false)
                onSubmitted?()
              } catch { model.notice = error.localizedDescription }
            }
          }
          Button("Cancel", role: .cancel) {}
        } message: { selected in
          Text("\(selected)\n\n\(AgentControlOperation.recoveryWarning)")
        }
        if model.connected && !model.supportsAgentRecovery {
          Text("Update the Foundation client runtime to enable Recover Agent.")
            .font(.caption).foregroundStyle(.secondary)
        } else if paused {
          Text("Recovery is unavailable in manual mode.").font(.caption).foregroundStyle(.secondary)
        } else if model.recoveryPending(for: agentID) {
          Text("Check the existing control in Agent diagnostics before requesting recovery.")
            .font(.caption).foregroundStyle(.secondary)
        }
      }
    }
  }
}
