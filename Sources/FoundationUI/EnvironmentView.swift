import FoundationCore
import SwiftUI

struct AgentEnvironmentView: View {
  let model: AppModel
  let agentID: String
  private var query: ReadQuery { ReadQuery(.environment, id: agentID) }

  var body: some View {
    WorkspaceCard {
      HStack {
        Text("System & Foundation software").font(.headline)
        Spacer()
        Button("Refresh reported data") { Task { await model.load(query) } }
          .disabled(model.resource(query).loading)
      }
      ResourceContent(state: model.resource(query)) { value in
        if value["computers"]?.array?.isEmpty == true {
          Text(
            "No current computer report is available. The worker needs compatible environment reporting; an offline or older worker is not assumed healthy."
          )
          .font(.callout).foregroundStyle(.secondary)
        }
        ForEach(value["computers"]?.array ?? [], id: \.self) { computer in
          VStack(alignment: .leading, spacing: 12) {
            HStack {
              Text(computer["device_name"]?.string ?? "Enrolled computer").font(.headline)
              StateBadge(text: computer["stale"]?.boolean == true ? "Stale" : "Reported")
            }
            if let received = computer["received_at"]?.integer {
              Text(
                "Server received \(Date(timeIntervalSince1970: TimeInterval(received)).formatted())"
              )
              .font(.caption).foregroundStyle(.secondary)
            }
            let observation = computer["observation"] ?? .object([:])
            let system = observation["system"] ?? .object([:])
            LabeledContent("OS", value: EnvironmentDisplay.systemName(system))
            LabeledContent(
              "OS version / kernel",
              value:
                "\(system["os_version"]?.string ?? "Not reported") / \(system["kernel"]?.string ?? "Not reported")"
            )
            LabeledContent("Architecture", value: system["architecture"]?.string ?? "Not reported")
            LabeledContent("CPU", value: observation["cpu"]?["model"]?.string ?? "Not reported")
            LabeledContent(
              "Logical / physical cores",
              value:
                "\(observation["cpu"]?["logical_cores"]?.display ?? "?") / \(observation["cpu"]?["physical_cores"]?.display ?? "Not reported")"
            )
            LabeledContent(
              "Memory total", value: EnvironmentDisplay.bytes(observation["memory"]?["total_bytes"])
            )
            LabeledContent(
              "Memory available",
              value: EnvironmentDisplay.bytes(observation["memory"]?["available_bytes"]))
            LabeledContent(
              "Memory free", value: EnvironmentDisplay.bytes(observation["memory"]?["free_bytes"]))
            LabeledContent(
              "State filesystem total / available",
              value:
                "\(EnvironmentDisplay.bytes(observation["disk"]?["total_bytes"])) / \(EnvironmentDisplay.bytes(observation["disk"]?["available_bytes"]))"
            )
            Divider()
            ForEach(observation["executables"]?.array ?? [], id: \.self) { executable in
              VStack(alignment: .leading, spacing: 5) {
                HStack {
                  Text(executable["name"]?.string ?? "Foundation executable").font(.headline)
                  StateBadge(text: executable["state"]?.string ?? "Unknown")
                }
                LabeledContent(
                  "Installed version", value: executable["version"]?.string ?? "Not reported")
                LabeledContent(
                  "Installed source", value: executable["commit"]?.string ?? "Not reported")
                if executable["running"]?.boolean == true {
                  LabeledContent(
                    "Running version / source",
                    value:
                      "\(executable["running_version"]?.string ?? "Not reported") / \(executable["running_commit"]?.string ?? "Not reported")"
                  )
                }
                if let hash = executable["sha256"]?.string {
                  Text("SHA256 \(hash)").font(.caption.monospaced()).textSelection(.enabled)
                }
              }.padding(.vertical, 6)
            }
            if !(observation["problems"]?.array?.isEmpty ?? true) {
              JSONInspector(
                value: observation["problems"] ?? .array([]),
                title: "Unavailable observations and safe error codes")
            }
            JSONInspector(
              value: computer, title: "Exact public report, computer binding and timestamps")
          }.padding(.vertical, 10)
        }
        Text(
          "Reports are computer/key-generation bound. Freshness uses server receipt time; reported resources do not prove task progress or permission to use them."
        )
        .font(.caption).foregroundStyle(.secondary)
      }
    }
    .task(id: query) {
      model.retainObservation(query)
      await model.load(query)
    }
    .onDisappear { model.releaseObservation(query) }
  }
}
