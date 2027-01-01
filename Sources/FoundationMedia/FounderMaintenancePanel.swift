#if os(macOS)
  import AppKit
  import FoundationCore
  import SwiftUI

  public struct FounderMaintenancePanel: View {
    let model: AppModel
    let query: ReadQuery
    let value: JSONValue
    @State private var selection: Selection?

    public init(model: AppModel, query: ReadQuery, value: JSONValue) {
      self.model = model
      self.query = query
      self.value = value
    }

    private struct Selection: Identifiable {
      let id = UUID()
      let binding: IdentityBinding
      let settings: ConnectionSettings
      let device: FounderMaintenance.Device?
      let record: FounderMaintenance.RecordClass?
    }

    private var enabled: Bool {
      let state = model.resource(query)
      return model.founderAdministrationAvailable && !state.loading && state.failure == nil
        && model.availableCommands.contains(
          query.kind == .devices ? "device revoke" : "retention prune")
    }

    public var body: some View {
      if model.actor?.founder == true, let binding = model.binding {
        VStack(alignment: .leading, spacing: 12) {
          if query.kind == .devices {
            computerList(binding)
          } else if query.kind == .retention {
            storage(binding)
          }
          if !enabled {
            Text(
              "Management requires a fresh report, Founder in manual mode and a compatible connection."
            )
            .font(.caption).foregroundStyle(.secondary)
          }
        }
        .sheet(item: $selection) { choice in
          if choice.device == nil && choice.record == nil {
            RegistrationSheet(model: model, binding: choice.binding, settings: choice.settings)
          } else {
            MaintenanceSheet(
              model: model, binding: choice.binding, settings: choice.settings,
              device: choice.device, record: choice.record)
          }
        }
      }
    }

    @ViewBuilder private func computerList(_ binding: IdentityBinding) -> some View {
      Text(
        "Each computer has its own credentials. All enrolled computers share your Founder identity and work slot."
      )
      .foregroundStyle(.secondary)
      if let devices = try? FounderMaintenance.devices(value, binding: binding) {
        Button("Enroll another computer…") {
          selection = Selection(
            binding: binding, settings: model.settings, device: nil, record: nil)
        }
        .disabled(
          !model.founderAdministrationAvailable
            || !model.availableCommands.contains("device register")
            || model.resource(query).failure != nil || model.resource(query).loading)
        ForEach(devices) { device in
          Divider()
          HStack {
            VStack(alignment: .leading, spacing: 4) {
              HStack {
                Text(device.name).bold()
                if binding.deviceID == device.id {
                  Label("This device", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                }
              }
              Text(device.id).font(.caption.monospaced()).textSelection(.enabled)
              Text("\(device.state.capitalized) · Generation \(device.generation)").font(.callout)
                .foregroundStyle(.secondary)
            }
            Spacer()
            if device.canRevoke(from: binding, devices: devices) {
              Button("Revoke…", role: .destructive) {
                selection = Selection(
                  binding: binding, settings: model.settings, device: device, record: nil)
              }
              .disabled(!enabled)
            }
          }
        }
      } else if model.preview {
        Text("Preview computer · Read only")
      } else {
        Label(
          "Refresh the device list to verify this connection.",
          systemImage: "exclamationmark.triangle"
        )
        .foregroundStyle(.orange)
      }
      Text(
        "Generate the signed public request on the new computer. Keep both private keys there and return only the exported connection profile to it. Revoke this computer from another active device."
      )
      .font(.callout).foregroundStyle(.secondary)
    }

    @ViewBuilder private func storage(_ binding: IdentityBinding) -> some View {
      HStack(spacing: 28) {
        amount("Database", value["database_bytes"])
        amount("Write-ahead log", value["wal_bytes"])
        amount("Stored files", value["file_store_bytes"])
      }
      TaskTimestamp(seconds: value["observed_at"]?.integer, label: "Observed")
      ForEach(Array((value["classes"]?.array ?? []).enumerated()), id: \.offset) { _, row in
        if let name = row["name"]?.string {
          let record = FounderMaintenance.RecordClass(rawValue: name)
          Divider()
          HStack {
            VStack(alignment: .leading, spacing: 4) {
              Text(record?.title ?? name.replacingOccurrences(of: "_", with: " ").capitalized)
                .bold()
              Text(
                "\(row["rows"]?.display ?? "–") rows · \(row["protected"]?.display ?? "0") protected"
              )
              if let policy = row["retention_policy"]?.string {
                Text(policy).font(.callout).foregroundStyle(.secondary)
              }
            }
            Spacer()
            if let record, record.canPrune(value) {
              Button("Review cleanup…") {
                selection = Selection(
                  binding: binding, settings: model.settings, device: nil, record: record)
              }.disabled(!enabled)
            }
          }
        }
      }
    }

    private func amount(_ title: String, _ amount: JSONValue?) -> some View {
      VStack(alignment: .leading) {
        Text(title).font(.caption).foregroundStyle(.secondary)
        if let bytes = amount?.integer {
          Text(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)).font(.headline)
        } else {
          Text("Unavailable")
        }
      }
    }
  }

  private struct RegistrationSheet: View {
    let model: AppModel
    let binding: IdentityBinding
    let settings: ConnectionSettings
    @Environment(\.dismiss) private var dismiss
    @State private var request: FounderMaintenance.Registration?
    @State private var change: Mutation?
    @State private var confirmed = false
    @State private var confirming = false
    @State private var running = false
    @State private var failure: String?
    @State private var completed: Proposal?

    private var unresolved: Proposal? {
      model.unresolved.first { $0.mutation.kind == .deviceRegister }
    }
    private var available: Bool {
      model.founderAdministrationAvailable && model.binding == binding && model.settings == settings
        && unresolved == nil && !running && completed == nil
    }

    var body: some View {
      VStack(alignment: .leading, spacing: 0) {
        Text("Enroll a Founder computer").font(.title2.bold()).padding()
        Divider()
        Form {
          Section("Signed public request") {
            Text(
              "This computer will share your Founder authority. Compare both fingerprints with the new computer before enrolling it."
            )
            Button("Choose public request…") { chooseRequest() }.disabled(!available)
            if let request {
              Text(request.name).bold()
              fingerprint("Request ID", request.requestID)
              fingerprint("SSH", request.sshFingerprint)
              fingerprint("Authentication", request.authFingerprint)
              Toggle("I verified this computer and both fingerprints.", isOn: $confirmed)
                .toggleStyle(.checkbox).disabled(!available)
            }
          }
          Section("New connection profile") {
            Button("Choose destination folder…") { chooseDestination() }
              .disabled(!available || request == nil)
            if let path = change?.localFilePath {
              Text(path).font(.caption.monospaced()).textSelection(.enabled)
            }
            Text(
              "Foundation creates a new private subfolder. Transfer profile.json to the new computer to finish activation. Never transfer private keys."
            ).foregroundStyle(.secondary)
          }
          if let completed {
            Label("Registration accepted · \(completed.id)", systemImage: "checkmark.circle.fill")
              .textSelection(.enabled)
            Button("Show profile in Finder") {
              if let path = completed.mutation.localFilePath {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
              }
            }
          } else if let unresolved {
            Text(
              "Enrollment may already have succeeded. Check the device list and reconcile operation \(unresolved.id) in Diagnostics before retrying."
            )
            .foregroundStyle(.orange).textSelection(.enabled)
          } else if let failure {
            Text(failure).foregroundStyle(.orange).textSelection(.enabled)
          }
        }.formStyle(.grouped)
        Divider()
        HStack {
          Button(completed == nil ? "Cancel" : "Done") { dismiss() }
            .keyboardShortcut(.cancelAction).disabled(running)
          Spacer()
          if running { ProgressView().controlSize(.small) }
          if completed == nil {
            Button("Review enrollment…") { confirming = true }
              .disabled(!available || !confirmed || change == nil)
          }
        }.padding()
      }.frame(width: 560, height: 610)
        .interactiveDismissDisabled(running)
        .alert("Grant Founder access?", isPresented: $confirming) {
          Button("Cancel", role: .cancel) {}
          Button("Enroll computer", role: .destructive) {
            guard let change, confirmed, available else { return }
            running = true
            Task {
              defer { running = false }
              do {
                guard model.binding == binding, model.settings == settings else {
                  throw CancellationError()
                }
                completed = try await model.perform(change)
              } catch { failure = error.localizedDescription }
            }
          }
        } message: {
          Text(
            "\(request?.name ?? "") will share Founder access on \(binding.instanceID). Export the connection profile to \(change?.localFilePath ?? "")?"
          )
        }
    }

    private func fingerprint(_ title: String, _ value: String) -> some View {
      VStack(alignment: .leading) {
        Text(title).font(.caption).foregroundStyle(.secondary)
        Text(value).font(.caption.monospaced()).textSelection(.enabled)
      }
    }

    private func chooseRequest() {
      let panel = NSOpenPanel()
      panel.title = "Select the signed public Foundation request"
      panel.allowsMultipleSelection = false
      panel.resolvesAliases = false
      guard panel.runModal() == .OK, let url = panel.url else { return }
      confirmed = false
      request = nil
      change = nil
      failure = nil
      do { request = try FounderMaintenance.Registration(file: url) } catch {
        failure = error.localizedDescription
      }
    }

    private func chooseDestination() {
      let panel = NSOpenPanel()
      panel.title = "Choose where to create a new private profile folder"
      panel.canChooseDirectories = true
      panel.canChooseFiles = false
      panel.allowsMultipleSelection = false
      panel.canCreateDirectories = true
      guard panel.runModal() == .OK, let url = panel.url else { return }
      change = nil
      failure = nil
      do { change = try request?.proposal(in: url) } catch { failure = error.localizedDescription }
    }
  }

  private struct MaintenanceSheet: View {
    let model: AppModel
    let binding: IdentityBinding
    let settings: ConnectionSettings
    let device: FounderMaintenance.Device?
    let record: FounderMaintenance.RecordClass?
    @Environment(\.dismiss) private var dismiss
    @State private var reason = ""
    @State private var age = ""
    @State private var keep = ""
    @State private var batch = "5000"
    @State private var progress = false
    @State private var preview: Proposal?
    @State private var failure: String?
    @State private var pending: Mutation?
    @State private var confirming = false

    private var enabled: Bool {
      model.founderAdministrationAvailable && model.binding == binding && model.settings == settings
        && !progress
        && !model.unresolved.contains { item in
          if let device {
            return item.mutation.kind == .deviceRevoke && item.mutation.target == device.id
          }
          return item.mutation.kind == .retentionPrune
        }
    }

    private var previewRequest: Mutation? {
      try? record?.preview(ageHours: age, keep: keep, batch: batch, reason: reason)
    }

    private var inspected: Proposal? {
      guard let preview, preview.mutation == previewRequest else { return nil }
      return preview
    }

    private var action: String { device == nil ? "Delete records" : "Revoke device" }

    var body: some View {
      VStack(spacing: 0) {
        Text(device == nil ? "Review server cleanup" : "Review device revocation")
          .font(.title2.bold()).frame(maxWidth: .infinity, alignment: .leading).padding()
        Divider()
        Form {
          if let device {
            Section("Selected computer") {
              Text(device.name).font(.headline)
              Text(device.id).font(.callout.monospaced()).textSelection(.enabled)
              Text(
                "Revocation permanently invalidates this computer’s credentials and disconnects it. Other Founder computers stay enrolled."
              )
            }
          }
          if let record {
            Section(record.title) {
              TextField("Minimum age in hours", text: $age, prompt: Text("At least 1"))
              TextField("Keep newest rows", text: $keep, prompt: Text("0 or more"))
              TextField("Maximum batch", text: $batch, prompt: Text("1 to 50,000"))
              Text(
                "Only this class is affected. Recovery evidence and occurrence records stay protected. Removing rows may leave the database file at its current size."
              )
              .font(.callout)
              if record == .feed {
                Text(
                  "Removing older updates advances the feed’s starting point. Clients behind it may need a full refresh."
                )
                .foregroundStyle(.orange)
              }
            }
          }
          Section("Reason") {
            TextField("Record a reason without credentials", text: $reason, axis: .vertical)
              .lineLimit(2...5)
          }
          if let record, let inspected, let count = record.count(inspected) {
            Section("Server preview") {
              Text("\(count) eligible rows").font(.headline)
              Text(
                count == 0
                  ? "No records qualify for this policy."
                  : "The server checks age again when you confirm. This batch can remove at most \(count) rows."
              )
            }
          }
          if let failure {
            Label(failure, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
              .textSelection(.enabled)
          } else if !enabled && !progress {
            Text(
              "Check the original connection, manual mode and any unresolved proposal in Diagnostics."
            )
            .foregroundStyle(.secondary)
          }
        }.formStyle(.grouped).disabled(progress)
        Divider()
        HStack {
          Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).disabled(progress)
          Spacer()
          if progress { ProgressView().controlSize(.small) }
          if let record {
            Button("Preview") {
              do {
                let request = try record.preview(
                  ageHours: age, keep: keep, batch: batch, reason: reason)
                preview = nil
                submit(request, dry: true)
              } catch { failure = error.localizedDescription }
            }.disabled(!enabled)
          }
          Button(action + "…", role: .destructive) {
            do {
              pending = try finalRequest()
              confirming = true
            } catch { failure = error.localizedDescription }
          }.disabled(!enabled || (device == nil && (try? finalRequest()) == nil))
        }.padding()
      }
      .frame(width: 530, height: device == nil ? 570 : 380)
      .interactiveDismissDisabled(progress)
      .alert(action + "?", isPresented: $confirming) {
        Button("Cancel", role: .cancel) {}
        Button(action, role: .destructive) {
          guard let pending, (try? finalRequest()) == pending else { return }
          submit(pending, dry: false)
        }
      } message: {
        if let device {
          Text("Permanently revoke \(device.name) (\(device.id))? This cannot be undone.")
        } else if let record, let inspected, let count = record.count(inspected) {
          Text(
            "\(record.title) · Delete up to \(count) rows older than \(age) hours and keep at least \(keep) newest rows. This cannot be undone."
          )
        }
      }
    }

    private func finalRequest() throws -> Mutation {
      if let device { return try device.revoke(reason: reason) }
      guard let inspected else { throw CLIFailure.invalid("Preview the current policy first.") }
      return try FounderMaintenance.prune(after: inspected)
    }

    private func submit(_ change: Mutation, dry: Bool) {
      guard enabled else { return }
      progress = true
      failure = nil
      Task {
        defer { progress = false }
        do {
          guard model.binding == binding, model.settings == settings else {
            throw CancellationError()
          }
          let receipt = try await model.perform(change, notifyOnSuccess: !dry)
          if dry {
            preview = receipt
          } else {
            dismiss()
          }
        } catch { failure = error.localizedDescription }
      }
    }
  }
#endif
