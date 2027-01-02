import Foundation

public enum HumanWritePolicy {
  public static func check(
    _ mutation: Mutation, actor: AgentSnapshot, binding: IdentityBinding,
    basis: JSONValue? = nil, project: JSONValue? = nil
  ) throws {
    try mutation.validate()
    guard actor.id == binding.agentID, actor.active else {
      throw CLIFailure(
        code: "permission-denied", message: "The active local identity does not match this action.")
    }
    guard
      actor.mode == "manual" || mutation.kind == .messageRead
        || mutation.kind == .roomRead || mutation.kind == .roomMessageRead
        || (mutation.isAgentControl && actor.founder)
        || (mutation.kind == .signInRequest && actor.founder)
        || (mutation.kind == .usageReset && actor.founder)
        || mutation.kind == .usageReport
        || (mutation.isSharing && actor.founder)
        || (mutation.kind == .sessionClose && actor.founder
          && basis?["purpose"]?.string == "sharing")
        || (mutation.isPause && actor.founder)
        || (mutation.kind == .cliCommand && actor.founder
          && ChatCommandPolicy.cliAllowsAIMode(
            arguments: mutation.body["arguments"]?.array?.compactMap(\.string) ?? []))
    else {
      throw CLIFailure(
        code: "prerequisite",
        message:
          "Human publishing requires confirmed authoritative manual mode. Only Founder may pause automation."
      )
    }
    let projectAuthority =
      actor.founder || project?["delegates"]?.array?.contains(.string(actor.id)) == true
    if let revision = mutation.revision {
      let basisRevision: Int64?
      switch mutation.kind {
      case .agentPreferences:
        basisRevision = basis?["preferences"]?["revision"]?.integer ?? 1
      case .usageReset:
        basisRevision =
          basis?["usage"]?["revision"]?.integer
          ?? (basis?["agent_id"] != nil ? basis?["revision"]?.integer : nil) ?? 1
      default:
        basisRevision = basis?["revision"]?.integer
      }
      let creating = mutation.kind == .responsibilitySet && mutation.target.isEmpty && revision == 0
      guard creating || (basis != nil && basisRevision == revision) else {
        throw CLIFailure(
          code: "conflict",
          message:
            "The basis revision changed. Your draft is retained; review current versus draft before a new proposal."
        )
      }
    }
    switch mutation.kind {
    case .diagnosticRefresh, .sessionRepair, .runtimeReset, .nativeRestart, .localModelInit:
      guard actor.founder else {
        throw denied(
          "Only Founder may inspect, recover, reset, restart or initialize a local model on an agent through protected controls."
        )
      }
      if mutation.kind == .sessionRepair {
        guard let basis else {
          throw CLIFailure.invalid("Read a fresh diagnostic operation before recovering a session.")
        }
        let operation = try AgentControlOperation(basis)
        guard operation.id == mutation.inspectionID, operation.targetID == mutation.target,
          operation.value["requester_id"]?.string == actor.id, operation.remainingSeconds() > 0,
          let fence = operation.recoverableFence,
          fence["session_id"] == mutation.body["session_id"],
          fence["fingerprint"] == mutation.body["expected_fence"]
        else {
          throw denied(
            "Session recovery requires this Founder's unexpired exact target/fence observation.")
        }
      }
    case .messageSend:
      guard mutation.body["recipient_id"]?.string != actor.id else {
        throw CLIFailure.invalid("Messages to yourself are not allowed. Choose another recipient.")
      }
    case .roomCreate:
      let roomKind = mutation.body["kind"]?.string ?? ""
      if roomKind == "direct" {
        let peers = (mutation.body["member_ids"]?.array?.compactMap(\.string) ?? [])
          .filter { $0 != actor.id }
        guard peers.count == 1 else {
          throw CLIFailure.invalid("Choose one other active agent for a 1:1 chat.")
        }
      } else if roomKind == "group" {
        let peers = Set(
          (mutation.body["member_ids"]?.array?.compactMap(\.string) ?? [])
            .filter { $0 != actor.id })
        guard !peers.isEmpty else {
          throw CLIFailure.invalid("Choose at least one other agent for a group chat.")
        }
      }
    case .sharingOpen, .sharingApprove, .sharingRevoke, .sharingSelect, .sharingInput,
      .sharingReleaseInput:
      guard actor.founder else {
        throw denied("Only Founder may operate sharing controls from this human app.")
      }
      if mutation.kind == .sharingOpen {
        guard basis?["agent_id"]?.string == mutation.target else {
          throw denied("Sharing must use the exact current selected target resource.")
        }
      }
      if mutation.kind == .sharingRevoke {
        if let purpose = basis?["purpose"]?.string, purpose != "sharing" {
          throw denied("Delegated viewing revocation applies only to sharing approvals.")
        }
        if basis?["active"]?.boolean == false {
          throw CLIFailure(
            code: "conflict",
            message: "This delegated viewing approval is no longer active.")
        }
      }
      if mutation.kind == .sharingInput || mutation.kind == .sharingReleaseInput, let basis {
        let state = SharingSessionPolicy.effectiveState(of: basis)
        if !state.isEmpty {
          if !SharingSessionPolicy.nonRetiredStates.contains(state) {
            throw CLIFailure(
              code: "conflict",
              message: "This sharing session is already retired.")
          }
          if !SharingSessionPolicy.liveSharingStates.contains(state) {
            throw CLIFailure(
              code: "prerequisite",
              message: "Input handoff requires an active sharing session.")
          }
        }
        if mutation.kind == .sharingInput {
          if let grantID = basis["grant_id"]?.string,
            !grantID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
          {
            throw denied("Delegated viewing sessions are view-only and cannot request input.")
          }
          if let requester = basis["requester_id"]?.string,
            !requester.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            requester != actor.id
          {
            throw denied("Input control can only be requested on Founder's own sharing session.")
          }
          if basis["open_requested"]?.boolean == false {
            throw CLIFailure(
              code: "prerequisite",
              message: "Open a live viewer before requesting input control.")
          }
        }
      }
    case .fileFinalize, .filePublish, .fileGrant, .fileDelete:
      guard basis?["owner_id"]?.string == actor.id else {
        throw denied("Only a file's owner may finalize, publish, grant or delete it.")
      }
    case .publicationChange:
      let creator = basis?["created_by"]?.string == actor.id
      let delegate =
        basis?["scope"]?.string == "project"
        && basis?["allow_project_edits"]?.boolean == true
        && project?["archived"]?.boolean == false
        && project?["delegates"]?.array?.contains(.string(actor.id)) == true
      guard creator || delegate else {
        throw denied("Publication edits are creator-owned or explicitly project-delegated.")
      }
      if mutation.body["allow_project_edits"] != nil && !creator {
        throw denied("Only the publication creator may change delegated editing permission.")
      }
    case .announcementSend:
      guard basis?["actor_id"]?.string == actor.id, basis?["scope"] == mutation.body["scope"],
        (basis?["project_id"]?.string ?? "") == (mutation.body["project_id"]?.string ?? ""),
        (basis?["project_epoch"]?.integer ?? 0) == (mutation.body["project_epoch"]?.integer ?? 0),
        let recipients = basis?["recipients"]?.array,
        Set(recipients.compactMap { $0["agent_id"] })
          == Set(mutation.body["recipient_ids"]?.array ?? [])
      else { throw denied("Announcement requires this actor's exact current authorized audience.") }
    case .sessionClose:
      guard basis?["requester_id"]?.string == actor.id else {
        throw denied("Only this session's requester may close it from this app.")
      }
      if let basis {
        let state = SharingSessionPolicy.effectiveState(of: basis)
        if !state.isEmpty && !SharingSessionPolicy.nonRetiredStates.contains(state) {
          throw CLIFailure(
            code: "conflict",
            message: "This session is already retired.")
        }
      }
    case .agentAdd, .signInRequest, .assistanceGrant, .assistanceRevoke:
      guard actor.founder else {
        throw denied("Only Founder may add agents, request fresh sign-in or authorize assistance.")
      }
      if mutation.kind == .assistanceGrant && mutation.body["requester_id"]?.string != actor.id {
        throw denied("The app only authorizes assistance for its own enrolled requester.")
      }
    case .assistanceOpen:
      guard basis?["active"]?.boolean == true, basis?["requester_id"]?.string == actor.id,
        basis?["purpose"]?.string == "authentication", basis?["mode"] == mutation.body["mode"],
        (basis?["provider"]?.string ?? "").isEmpty
          || basis?["provider"] == mutation.body["provider"]
      else {
        throw denied("Only this active grant's exact authorized requester may open assistance.")
      }
    case .mode:
      guard actor.founder else { throw denied("Only Founder may change automation mode.") }
    case .usageReset:
      guard actor.founder else {
        throw denied("Only Founder may reset an agent's credit usage counter.")
      }
    case .usageReport:
      break
    case .agentPreferences:
      guard actor.founder || mutation.target == actor.id else {
        throw denied("Only Founder or this agent itself may change its preferred defaults.")
      }
    case .taskCreate:
      if mutation.body["skip_verification"]?.boolean == true {
        guard projectAuthority, project?.id == mutation.body["project_id"]?.string,
          project?["archived"]?.boolean == false, TaskVerificationPolicy.canSkip(mutation.body)
        else { throw denied("Skipping verification requires authority on an eligible project.") }
      }
      if (mutation.body["provider"]?.string ?? "") != "" && !projectAuthority {
        throw denied("Task provider/model preferences require current project authority.")
      }
    case .commentEdit:
      guard basis?["author_id"]?.string == actor.id else {
        throw denied("Only a comment's creator may edit it.")
      }
    case .messageRead, .messageReceipt, .requestReport:
      guard basis?["recipient_id"]?.string == actor.id, basis?["kind"]?.string != "agent-operation",
        basis?["agent_operation"] == nil
      else { throw denied("Only the recipient may acknowledge an ordinary message.") }
    case .projectDelegate:
      guard actor.founder, let basis, basis.id == mutation.target,
        basis["archived"]?.boolean == false, let id = mutation.body["agent_id"]?.string,
        id != actor.id, let revoke = mutation.body["revoke"]?.boolean,
        ProjectDelegation.Role(input: mutation.body).permits(id, on: basis, revoke: revoke)
      else { throw denied("Only Founder can manage roles on this active project.") }
    case .projectChange:
      guard projectAuthority else {
        throw denied("This project requires current Founder/delegate authority.")
      }
    case .responsibilitySet:
      guard actor.founder, project?["archived"]?.boolean == false,
        project?.id == mutation.body["project_id"]?.string,
        mutation.target.isEmpty
          || (basis?.id == mutation.target && basis?["project_id"] == mutation.body["project_id"])
      else {
        throw denied("Only Founder can assign responsibilities within the selected active project.")
      }
    case .noteSet:
      if mutation.body["scope"]?.string == "company" && !actor.founder {
        throw denied("Only Founder may publish company notes.")
      }
      if mutation.body["scope"]?.string == "project" && !projectAuthority {
        throw denied("Project notes require current project authority.")
      }
    case .taskChange:
      let change = mutation.body["kind"]?.string ?? ""
      if change == "verification-policy" {
        guard projectAuthority, let basis, basis.id == mutation.target,
          project?.id == basis["project_id"]?.string, project?["archived"]?.boolean == false,
          TaskVerificationPolicy.editable(basis),
          TaskVerificationPolicy.skips(basis) != mutation.body["skip_verification"]?.boolean
        else { throw denied("Only project authority can change verification before execution.") }
      }
      let ownAdhoc =
        basis?["project_id"]?.string == "project_adhoc"
        && project?["id"]?.string == "project_adhoc"
        && basis?["created_by"]?.string == actor.id
        && basis?["assignee_id"]?.string == actor.id
      let verifier =
        change == "verify" && project?.id == basis?["project_id"]?.string
        && project?["archived"]?.boolean == false && basis?["assignee_id"]?.string != actor.id
        && project?["verifiers"]?.array?.contains(.string(actor.id)) == true
      if basis?["project_id"]?.string == "project_adhoc" && !ownAdhoc && !projectAuthority
        && !verifier
      {
        throw denied("Only the Adhoc task's creator/assignee or project authority may change it.")
      }
      if ["assign", "provider", "approve", "verify", "recurrence", "recurrence-reconcile"]
        .contains(change) && !projectAuthority && !verifier
        && !(change == "approve" && ownAdhoc)
      {
        throw denied("This task decision requires current project authority.")
      }
      if change == "workspace" && basis?["assignee_id"]?.string != actor.id {
        throw denied("Only the assignee may select its workspace.")
      }
      if change == "stop" && !projectAuthority && basis?["assignee_id"]?.string != actor.id {
        throw denied("Only the assignee or project authority may request a stop.")
      }
      if ["approve", "verify"].contains(change) {
        guard mutation.body["spec_generation"] == basis?["spec_generation"] else {
          throw denied("Review the exact current specification first.")
        }
        let policy = basis?["policy"]
        if let required = policy?["required_actors"]?.array, !required.isEmpty,
          !required.contains(.string(actor.id))
        {
          throw denied("The named approver policy excludes this actor.")
        }
        let independent =
          policy?[change == "verify" ? "independent_verification" : "independent_readiness"]?
          .boolean == true
        if independent && basis?["assignee_id"]?.string == actor.id {
          throw denied("An independent actor must make this decision.")
        }
        if change == "verify" {
          guard basis?["status"]?.string == "completed",
            mutation.body["result_generation"] == basis?["result_generation"]
          else {
            throw denied("Verification requires the exact current completed result.")
          }
        }
      }
    case .cliCommand:
      let args = mutation.body["arguments"]?.array?.compactMap(\.string) ?? []
      guard actor.founder,
        actor.mode == "manual" || ChatCommandPolicy.cliAllowsAIMode(arguments: args)
      else {
        throw denied(
          "Direct CLI writes require Founder authority and confirmed authoritative manual mode.")
      }
    default: break
    }
  }

  private static func denied(_ message: String) -> CLIFailure {
    .init(code: "permission-denied", message: message)
  }
}
