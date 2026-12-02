import Foundation

public struct CreditUsageTotalsRecord: Equatable, Sendable {
  public let microCredits: Int64
  public let credits: String
  public let invocations: Int64
  public let inputTokens: Int64
  public let cachedInputTokens: Int64
  public let cacheWriteTokens: Int64
  public let outputTokens: Int64
  public let reasoningTokens: Int64
  public let totalTokens: Int64
  public let premiumRequestsMicro: Int64
  public let nanoAIU: Int64
  public let durationMS: Int64

  public init(_ value: JSONValue) throws {
    microCredits = value["micro_credits"]?.integer ?? 0
    invocations = value["invocations"]?.integer ?? 0
    inputTokens = value["input_tokens"]?.integer ?? 0
    cachedInputTokens = value["cached_input_tokens"]?.integer ?? 0
    cacheWriteTokens = value["cache_write_tokens"]?.integer ?? 0
    outputTokens = value["output_tokens"]?.integer ?? 0
    reasoningTokens = value["reasoning_tokens"]?.integer ?? 0
    totalTokens =
      value["total_tokens"]?.integer
      ?? (inputTokens + cacheWriteTokens + outputTokens)
    premiumRequestsMicro = value["premium_requests_micro"]?.integer ?? 0
    nanoAIU = value["nano_aiu"]?.integer ?? 0
    durationMS = value["duration_ms"]?.integer ?? 0
    guard microCredits >= 0, invocations >= 0, inputTokens >= 0, cachedInputTokens >= 0,
      cacheWriteTokens >= 0, outputTokens >= 0, reasoningTokens >= 0, totalTokens >= 0
    else {
      throw CLIFailure.protocolError("Credit usage totals contain negative metrics.")
    }
    credits = value["credits"]?.string ?? Self.formatMicroCredits(microCredits)
  }

  public init(
    microCredits: Int64 = 0, invocations: Int64 = 0, inputTokens: Int64 = 0,
    cachedInputTokens: Int64 = 0, cacheWriteTokens: Int64 = 0, outputTokens: Int64 = 0,
    reasoningTokens: Int64 = 0, totalTokens: Int64? = nil, premiumRequestsMicro: Int64 = 0,
    nanoAIU: Int64 = 0, durationMS: Int64 = 0
  ) {
    self.microCredits = microCredits
    self.credits = Self.formatMicroCredits(microCredits)
    self.invocations = invocations
    self.inputTokens = inputTokens
    self.cachedInputTokens = cachedInputTokens
    self.cacheWriteTokens = cacheWriteTokens
    self.outputTokens = outputTokens
    self.reasoningTokens = reasoningTokens
    self.totalTokens = totalTokens ?? (inputTokens + cacheWriteTokens + outputTokens)
    self.premiumRequestsMicro = premiumRequestsMicro
    self.nanoAIU = nanoAIU
    self.durationMS = durationMS
  }

  public var jsonValue: JSONValue {
    var fields: [String: JSONValue] = [
      "micro_credits": .integer(microCredits),
      "credits": .string(credits),
      "invocations": .integer(invocations),
      "input_tokens": .integer(inputTokens),
      "cached_input_tokens": .integer(cachedInputTokens),
      "cache_write_tokens": .integer(cacheWriteTokens),
      "output_tokens": .integer(outputTokens),
      "reasoning_tokens": .integer(reasoningTokens),
      "total_tokens": .integer(totalTokens),
    ]
    if premiumRequestsMicro > 0 {
      fields["premium_requests_micro"] = .integer(premiumRequestsMicro)
    }
    if nanoAIU > 0 { fields["nano_aiu"] = .integer(nanoAIU) }
    if durationMS > 0 { fields["duration_ms"] = .integer(durationMS) }
    return .object(fields)
  }

  public static func formatMicroCredits(_ micro: Int64) -> String {
    if micro == 0 { return "0" }
    let neg = micro < 0
    let absVal = neg ? -micro : micro
    let whole = absVal / 1_000_000
    let frac = absVal % 1_000_000
    let prefix = neg ? "-" : ""
    if frac == 0 { return "\(prefix)\(whole)" }
    var fracStr = String(format: "%06lld", frac)
    while fracStr.last == "0" { fracStr.removeLast() }
    return "\(prefix)\(whole).\(fracStr)"
  }
}

public struct ProviderCreditUsageRecord: Equatable, Identifiable, Sendable {
  public var id: String { provider }
  public let provider: String
  public let totals: CreditUsageTotalsRecord

  public init(_ value: JSONValue) throws {
    provider = try value.requiredString("provider")
    totals = try CreditUsageTotalsRecord(value["totals"] ?? .object([:]))
  }

  public var providerLabel: String {
    CreditUsageFormatting.providerLabel(provider)
  }
}

public struct AgentCreditUsageRecord: Equatable, Sendable {
  public let agentID: String
  public let revision: Int64
  public let totals: CreditUsageTotalsRecord
  public let byProvider: [ProviderCreditUsageRecord]
  public let lastUsedAt: Int64
  public let resetAt: Int64
  public let resetBy: String
  public let resetReason: String
  public let updatedAt: Int64
  public let raw: JSONValue

  public init(_ value: JSONValue, expectedAgentID: String? = nil) throws {
    agentID = try value.requiredString("agent_id")
    if let expectedAgentID, !expectedAgentID.isEmpty, agentID != expectedAgentID {
      throw CLIFailure.protocolError("Credit usage record belongs to a different agent.")
    }
    revision = try value.requiredInteger("revision")
    guard revision >= 1 else {
      throw CLIFailure.protocolError("Credit usage revision must be positive.")
    }
    totals = try CreditUsageTotalsRecord(value["totals"] ?? .object([:]))
    byProvider = try (value["by_provider"]?.array ?? []).map(ProviderCreditUsageRecord.init)
    lastUsedAt = value["last_used_at"]?.integer ?? 0
    resetAt = value["reset_at"]?.integer ?? 0
    resetBy = value["reset_by"]?.string ?? ""
    resetReason = value["reset_reason"]?.string ?? ""
    updatedAt = value["updated_at"]?.integer ?? 0
    raw = value
  }
}

public struct AgentPeriodUsageRecord: Equatable, Identifiable, Sendable {
  public var id: String { agentID }
  public let agentID: String
  public let agentName: String
  public let totals: CreditUsageTotalsRecord
  public let byProvider: [ProviderCreditUsageRecord]
  public let lastUsedAt: Int64

  public init(_ value: JSONValue) throws {
    agentID = try value.requiredString("agent_id")
    agentName = value["agent_name"]?.string ?? agentID
    totals = try CreditUsageTotalsRecord(value["totals"] ?? .object([:]))
    byProvider = try (value["by_provider"]?.array ?? []).map(ProviderCreditUsageRecord.init)
    lastUsedAt = value["last_used_at"]?.integer ?? 0
  }
}

public struct UsageEventRecord: Equatable, Identifiable, Sendable {
  public let id: String
  public let agentID: String
  public let invocationID: String
  public let taskID: String
  public let runID: String
  public let phase: String
  public let provider: String
  public let model: String
  public let outcome: String
  public let creditSource: String
  public let tokenSource: String
  public let invocations: Int64
  public let inputTokens: Int64
  public let cachedInputTokens: Int64
  public let cacheWriteTokens: Int64
  public let outputTokens: Int64
  public let reasoningTokens: Int64
  public let totalTokens: Int64
  public let microCredits: Int64
  public let credits: String
  public let durationMS: Int64
  public let recordedAt: Int64
  public let raw: JSONValue

  public init(_ value: JSONValue) throws {
    id = try value.requiredString("id")
    agentID = try value.requiredString("agent_id")
    invocationID = try value.requiredString("invocation_id")
    taskID = value["task_id"]?.string ?? ""
    runID = value["run_id"]?.string ?? ""
    phase = try value.requiredString("phase")
    provider = try value.requiredString("provider")
    model = value["model"]?.string ?? ""
    outcome = value["outcome"]?.string ?? ""
    creditSource = value["credit_source"]?.string ?? "estimated"
    tokenSource = value["token_source"]?.string ?? "none"
    invocations = max(1, value["invocations"]?.integer ?? 1)
    inputTokens = value["input_tokens"]?.integer ?? 0
    cachedInputTokens = value["cached_input_tokens"]?.integer ?? 0
    cacheWriteTokens = value["cache_write_tokens"]?.integer ?? 0
    outputTokens = value["output_tokens"]?.integer ?? 0
    reasoningTokens = value["reasoning_tokens"]?.integer ?? 0
    totalTokens =
      value["total_tokens"]?.integer
      ?? (inputTokens + cacheWriteTokens + outputTokens)
    microCredits = value["micro_credits"]?.integer ?? 0
    credits = value["credits"]?.string ?? CreditUsageTotalsRecord.formatMicroCredits(microCredits)
    durationMS = value["duration_ms"]?.integer ?? 0
    recordedAt = try value.requiredInteger("recorded_at")
    raw = value
  }
}

public struct UsageQueryResultRecord: Equatable, Sendable {
  public let startAt: Int64
  public let endAt: Int64
  public let agentID: String
  public let serverObservedAt: Int64
  public let totals: CreditUsageTotalsRecord
  public let byAgent: [AgentPeriodUsageRecord]
  public let byProvider: [ProviderCreditUsageRecord]
  public var events: [UsageEventRecord]
  public var nextCursor: String?
  public let raw: JSONValue

  public init(_ value: JSONValue) throws {
    startAt = try value.requiredInteger("start_at")
    endAt = try value.requiredInteger("end_at")
    agentID = value["agent_id"]?.string ?? ""
    serverObservedAt = try value.requiredInteger("server_observed_at")
    totals = try CreditUsageTotalsRecord(value["totals"] ?? .object([:]))
    byAgent = try (value["by_agent"]?.array ?? []).map(AgentPeriodUsageRecord.init)
    byProvider = try (value["by_provider"]?.array ?? []).map(ProviderCreditUsageRecord.init)
    events = try (value["events"]?.array ?? []).map(UsageEventRecord.init)
    nextCursor = value["next_cursor"]?.string.flatMap { $0.isEmpty ? nil : $0 }
    raw = value
  }
}

public enum CreditUsageRangePreset: String, CaseIterable, Identifiable, Sendable {
  case today = "Today"
  case last7Days = "Last 7 days"
  case last30Days = "Last 30 days"
  case thisMonth = "This month"
  case custom = "Custom"

  public var id: String { rawValue }

  public func dates(now: Date = Date(), calendar: Calendar = .current) -> (start: Date, end: Date)?
  {
    let endOfToday = calendar.startOfDay(for: now)
    switch self {
    case .today:
      return (endOfToday, endOfToday)
    case .last7Days:
      let start = calendar.date(byAdding: .day, value: -6, to: endOfToday) ?? endOfToday
      return (start, endOfToday)
    case .last30Days:
      let start = calendar.date(byAdding: .day, value: -29, to: endOfToday) ?? endOfToday
      return (start, endOfToday)
    case .thisMonth:
      let comps = calendar.dateComponents([.year, .month], from: endOfToday)
      let start = calendar.date(from: comps) ?? endOfToday
      return (start, endOfToday)
    case .custom:
      return nil
    }
  }
}

public enum CreditUsageFormatting {
  public static func providerLabel(_ provider: String) -> String {
    [
      "copilot": "Copilot",
      "codex": "Codex",
      "antigravity": "Antigravity CLI",
      "local": "Local",
      "openai": "OpenAI",
      "anthropic": "Anthropic",
      "gemini": "Google Gemini",
      "openai-compatible": "Custom HTTPS",
    ][provider] ?? provider
  }

  public static func compactSummary(from agent: JSONValue) -> String? {
    guard let usage = agent["usage"], usage != .null,
      let totals = try? CreditUsageTotalsRecord(usage["totals"] ?? .object([:]))
    else { return nil }
    if totals.invocations == 0 && totals.microCredits == 0 {
      if (usage["reset_at"]?.integer ?? 0) > 0 {
        return "0 credits (reset)"
      }
      return "0 credits"
    }
    let runWord = totals.invocations == 1 ? "run" : "runs"
    return "\(totals.credits) credits · \(totals.invocations) \(runWord)"
  }

  public static func formatTokens(_ count: Int64) -> String {
    if count >= 1_000_000 {
      return String(format: "%.2fM", Double(count) / 1_000_000.0)
    }
    if count >= 10_000 {
      return String(format: "%.1fK", Double(count) / 1_000.0)
    }
    return NumberFormatter.localizedString(from: NSNumber(value: count), number: .decimal)
  }

  public static func unixBounds(
    startDate: Date, endDate: Date, calendar: Calendar = .current
  ) -> (start: Int64, end: Int64) {
    let dayStart = calendar.startOfDay(for: min(startDate, endDate))
    let dayEndBase = calendar.startOfDay(for: max(startDate, endDate))
    let nextDay =
      calendar.date(byAdding: .day, value: 1, to: dayEndBase)
      ?? dayEndBase.addingTimeInterval(86_400)
    let startSec = max(1, Int64(dayStart.timeIntervalSince1970))
    let endSec = max(startSec, Int64(nextDay.timeIntervalSince1970) - 1)
    return (startSec, endSec)
  }
}
