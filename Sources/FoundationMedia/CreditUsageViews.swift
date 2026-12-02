import FoundationCore
import SwiftUI

public struct AgentCreditUsageCard: View {
  let model: AppModel
  let agentID: String
  let onReset: ((JSONValue) -> Void)?
  let onOpenDateRange: (() -> Void)?
  private var query: ReadQuery { ReadQuery(.usage, id: agentID) }

  public init(
    model: AppModel,
    agentID: String,
    onReset: ((JSONValue) -> Void)? = nil,
    onOpenDateRange: (() -> Void)? = nil
  ) {
    self.model = model
    self.agentID = agentID
    self.onReset = onReset
    self.onOpenDateRange = onOpenDateRange
  }

  public var body: some View {
    let state = model.resource(query)
    VStack(alignment: .leading, spacing: 14) {
      HStack {
        Label("Credit usage", systemImage: "creditcard")
          .font(.headline)
        Spacer()
        Button("Refresh") { Task { await model.load(query) } }
          .disabled(state.loading)
          .controlSize(.small)
      }
      if let failure = state.failure {
        Text(failure).font(.callout).foregroundStyle(.red)
      }
      if state.initialLoading {
        ProgressView("Loading credit usage...")
      } else if let raw = state.value ?? model.agents.first(where: { $0.id == agentID })?["usage"],
        let usage = try? AgentCreditUsageRecord(raw, expectedAgentID: agentID)
      {
        HStack(alignment: .firstTextBaseline, spacing: 18) {
          VStack(alignment: .leading, spacing: 4) {
            Text(usage.totals.credits)
              .font(.system(size: 28, weight: .semibold, design: .rounded))
              .accessibilityIdentifier("agent-usage-credits")
            Text("credits since reset")
              .font(.caption)
              .foregroundStyle(.secondary)
          }
          Spacer()
          VStack(alignment: .trailing, spacing: 4) {
            Text("\(usage.totals.invocations)")
              .font(.title3.weight(.semibold))
            Text(usage.totals.invocations == 1 ? "invocation" : "invocations")
              .font(.caption)
              .foregroundStyle(.secondary)
          }
          VStack(alignment: .trailing, spacing: 4) {
            Text(CreditUsageFormatting.formatTokens(usage.totals.totalTokens))
              .font(.title3.weight(.semibold))
            Text("tokens")
              .font(.caption)
              .foregroundStyle(.secondary)
          }
        }

        if usage.totals.totalTokens > 0 {
          Text(
            "Input \(CreditUsageFormatting.formatTokens(usage.totals.inputTokens)) · Cached \(CreditUsageFormatting.formatTokens(usage.totals.cachedInputTokens)) · Output \(CreditUsageFormatting.formatTokens(usage.totals.outputTokens))"
              + (usage.totals.reasoningTokens > 0
                ? " · Reasoning \(CreditUsageFormatting.formatTokens(usage.totals.reasoningTokens))"
                : "")
          )
          .font(.caption)
          .foregroundStyle(.secondary)
        }

        if !usage.byProvider.isEmpty {
          Divider()
          VStack(alignment: .leading, spacing: 8) {
            Text("By provider").font(.subheadline.weight(.semibold))
            ForEach(usage.byProvider) { item in
              HStack {
                Text(item.providerLabel).font(.callout.weight(.medium))
                Spacer()
                Text(
                  "\(item.totals.credits) credits · \(item.totals.invocations) \(item.totals.invocations == 1 ? "run" : "runs") · \(CreditUsageFormatting.formatTokens(item.totals.totalTokens)) tok"
                )
                .font(.caption)
                .foregroundStyle(.secondary)
              }
            }
          }
        }

        if usage.lastUsedAt > 0 {
          LabeledContent(
            "Last recorded",
            value: Date(timeIntervalSince1970: TimeInterval(usage.lastUsedAt)).formatted(
              date: .abbreviated, time: .shortened)
          )
          .font(.caption)
        }
        if usage.resetAt > 0 {
          VStack(alignment: .leading, spacing: 4) {
            LabeledContent(
              "Last reset",
              value: Date(timeIntervalSince1970: TimeInterval(usage.resetAt)).formatted(
                date: .abbreviated, time: .shortened)
            )
            .font(.caption)
            if !usage.resetReason.isEmpty {
              Text("Reset reason: \(usage.resetReason)")
                .font(.caption)
                .foregroundStyle(.secondary)
            }
          }
        }

        if model.actor?.founder == true {
          Divider()
          HStack(spacing: 12) {
            if let onReset {
              Button(role: .destructive) {
                onReset(usage.raw)
              } label: {
                Label("Reset usage...", systemImage: "arrow.counterclockwise")
              }
              .disabled(!model.founderAgentControlsAvailable || model.writing)
              .accessibilityIdentifier("reset-agent-usage")
            }
            if let onOpenDateRange {
              Button {
                onOpenDateRange()
              } label: {
                Label("Query by date range...", systemImage: "calendar")
              }
              .accessibilityIdentifier("query-agent-usage-range")
            }
          }
        }
        TaskRecordDisclosure(value: usage.raw, title: "Usage counter details")
      } else {
        Text("0 credits recorded.").font(.callout).foregroundStyle(.secondary)
        if model.actor?.founder == true, let onOpenDateRange {
          Button {
            onOpenDateRange()
          } label: {
            Label("Query by date range...", systemImage: "calendar")
          }
        }
      }
    }
    .padding(16)
    .background(.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
    .task(id: query) {
      model.retainObservation(query)
      await model.load(query)
    }
    .onDisappear { model.releaseObservation(query) }
  }
}

public struct FounderCreditUsageExplorer: View {
  @Bindable var model: AppModel
  let onResetAgent: (String, JSONValue?) -> Void

  @State private var preset: CreditUsageRangePreset = .last7Days
  @State private var startDate: Date = {
    let today = Calendar.current.startOfDay(for: Date())
    return Calendar.current.date(byAdding: .day, value: -6, to: today) ?? today
  }()
  @State private var endDate: Date = Calendar.current.startOfDay(for: Date())
  @State private var result: UsageQueryResultRecord?
  @State private var loading = false
  @State private var loadingMore = false
  @State private var errorMessage: String?

  public init(model: AppModel, onResetAgent: @escaping (String, JSONValue?) -> Void) {
    self.model = model
    self.onResetAgent = onResetAgent
  }

  private var bounds: (start: Int64, end: Int64) {
    CreditUsageFormatting.unixBounds(startDate: startDate, endDate: endDate)
  }

  private var liveSubscriptionQuery: ReadQuery {
    let b = bounds
    return ReadQuery(
      .usageQuery,
      id: model.selectedUsageAgentID,
      start: String(b.start),
      end: String(b.end))
  }

  public var body: some View {
    if model.actor?.founder != true {
      VStack(alignment: .leading, spacing: 10) {
        Label("Founder authority required", systemImage: "lock.fill")
          .font(.headline)
        Text(
          "Only Founder may query historical credit usages by date range or reset an agent's usage counter."
        )
        .foregroundStyle(.secondary)
      }
      .padding(16)
      .background(.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
      .accessibilityIdentifier("usage-founder-only-notice")
    } else {
      VStack(alignment: .leading, spacing: 18) {
        filterControls
        if let errorMessage {
          Text(errorMessage).font(.callout).foregroundStyle(.red)
        }
        if loading && result == nil {
          ProgressView("Querying credit usages...")
        }
        if let result {
          periodSummaryCard(result)
          byAgentCard(result)
          if !result.byProvider.isEmpty {
            byProviderCard(result)
          }
          eventsCard(result)
        }
        allAgentsResetCard
      }
      .task(id: "\(bounds.start)-\(bounds.end)-\(model.selectedUsageAgentID)-\(model.connected)") {
        await runQuery()
      }
      .onChange(of: model.resource(ReadQuery(.agents)).capturedAt) { _, _ in
        Task { await runQuery() }
      }
    }
  }

  private var filterControls: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Date range & filter").font(.headline)
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 14) {
          presetPicker
          datePickers
          agentFilterPicker
          Spacer()
          queryButton
        }
        VStack(alignment: .leading, spacing: 10) {
          HStack {
            presetPicker
            Spacer()
            queryButton
          }
          datePickers
          agentFilterPicker
        }
      }
    }
    .padding(16)
    .background(.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
  }

  private var presetPicker: some View {
    Picker(
      "Range",
      selection: Binding(
        get: { preset },
        set: { next in
          preset = next
          if let range = next.dates() {
            startDate = range.start
            endDate = range.end
          }
        })
    ) {
      ForEach(CreditUsageRangePreset.allCases) { item in
        Text(item.rawValue).tag(item)
      }
    }
    .accessibilityIdentifier("usage-range-preset")
  }

  private var datePickers: some View {
    HStack(spacing: 12) {
      DatePicker(
        "From",
        selection: Binding(
          get: { startDate },
          set: {
            preset = .custom
            startDate = $0
            if endDate < $0 { endDate = $0 }
          }),
        displayedComponents: [.date]
      )
      .accessibilityIdentifier("usage-start-date")
      DatePicker(
        "To",
        selection: Binding(
          get: { endDate },
          set: {
            preset = .custom
            endDate = $0
            if startDate > $0 { startDate = $0 }
          }),
        displayedComponents: [.date]
      )
      .accessibilityIdentifier("usage-end-date")
    }
  }

  private var agentFilterPicker: some View {
    Picker("Agent", selection: $model.selectedUsageAgentID) {
      Text("All agents").tag("")
      ForEach(model.agents, id: \.id) { agent in
        Text(agent["name"]?.string ?? agent.id ?? "Agent").tag(agent.id ?? "")
      }
    }
    .accessibilityIdentifier("usage-agent-filter")
  }

  private var queryButton: some View {
    Button {
      Task { await runQuery() }
    } label: {
      Label("Query", systemImage: "magnifyingglass")
    }
    .buttonStyle(.borderedProminent)
    .disabled(loading || !model.connected)
    .accessibilityIdentifier("usage-run-query")
  }

  private func periodSummaryCard(_ res: UsageQueryResultRecord) -> some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text("Selected period totals").font(.headline)
        Spacer()
        Text(
          "\(Date(timeIntervalSince1970: TimeInterval(res.startAt)).formatted(date: .abbreviated, time: .omitted)) – \(Date(timeIntervalSince1970: TimeInterval(res.endAt)).formatted(date: .abbreviated, time: .omitted))"
        )
        .font(.caption)
        .foregroundStyle(.secondary)
      }
      HStack(alignment: .firstTextBaseline, spacing: 24) {
        VStack(alignment: .leading, spacing: 4) {
          Text(res.totals.credits)
            .font(.system(size: 30, weight: .bold, design: .rounded))
            .accessibilityIdentifier("usage-period-credits")
          Text("total credits")
            .font(.caption).foregroundStyle(.secondary)
        }
        VStack(alignment: .leading, spacing: 4) {
          Text("\(res.totals.invocations)")
            .font(.title2.weight(.semibold))
          Text(res.totals.invocations == 1 ? "invocation" : "invocations")
            .font(.caption).foregroundStyle(.secondary)
        }
        VStack(alignment: .leading, spacing: 4) {
          Text(CreditUsageFormatting.formatTokens(res.totals.totalTokens))
            .font(.title2.weight(.semibold))
          Text("total tokens")
            .font(.caption).foregroundStyle(.secondary)
        }
      }
      if res.totals.totalTokens > 0 {
        Text(
          "Input \(CreditUsageFormatting.formatTokens(res.totals.inputTokens)) · Cached \(CreditUsageFormatting.formatTokens(res.totals.cachedInputTokens)) · Output \(CreditUsageFormatting.formatTokens(res.totals.outputTokens))"
            + (res.totals.reasoningTokens > 0
              ? " · Reasoning \(CreditUsageFormatting.formatTokens(res.totals.reasoningTokens))"
              : "")
        )
        .font(.caption).foregroundStyle(.secondary)
      }
      Text("Historical period queries include usage recorded before any counter resets.")
        .font(.caption).foregroundStyle(.secondary)
    }
    .padding(16)
    .background(.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
  }

  private func byAgentCard(_ res: UsageQueryResultRecord) -> some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Period usage by agent").font(.headline)
      if res.byAgent.isEmpty {
        Text("No agent credit usage recorded in this date range.")
          .font(.callout).foregroundStyle(.secondary)
      } else {
        ForEach(res.byAgent) { item in
          VStack(alignment: .leading, spacing: 6) {
            HStack {
              EntityLink(item.agentID, title: item.agentName).font(.subheadline.weight(.semibold))
              Spacer()
              Text("\(item.totals.credits) credits")
                .font(.subheadline.weight(.semibold))
            }
            HStack {
              Text(
                "\(item.totals.invocations) \(item.totals.invocations == 1 ? "invocation" : "invocations") · \(CreditUsageFormatting.formatTokens(item.totals.totalTokens)) tokens"
              )
              .font(.caption).foregroundStyle(.secondary)
              Spacer()
              let providersText = item.byProvider.map {
                "\($0.providerLabel): \($0.totals.credits)"
              }.joined(separator: ", ")
              if !providersText.isEmpty {
                Text(providersText).font(.caption).foregroundStyle(.secondary)
              }
            }
          }
          .padding(.vertical, 4)
          Divider()
        }
      }
    }
    .padding(16)
    .background(.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
  }

  private func byProviderCard(_ res: UsageQueryResultRecord) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      Text("Period usage by provider").font(.headline)
      ForEach(res.byProvider) { item in
        HStack {
          Text(item.providerLabel).font(.callout.weight(.medium))
          Spacer()
          Text(
            "\(item.totals.credits) credits · \(item.totals.invocations) \(item.totals.invocations == 1 ? "run" : "runs") · \(CreditUsageFormatting.formatTokens(item.totals.totalTokens)) tokens"
          )
          .font(.caption).foregroundStyle(.secondary)
        }
      }
    }
    .padding(16)
    .background(.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
  }

  private var allAgentsResetCard: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Active agent counters & reset").font(.headline)
      Text(
        "Resetting sets an agent's displayed active counter to 0 while keeping historical events queryable above."
      )
      .font(.caption).foregroundStyle(.secondary)
      ForEach(model.agents, id: \.id) { agent in
        if let id = agent.id {
          HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
              Text(agent["name"]?.string ?? id).font(.subheadline.weight(.semibold))
              Text(CreditUsageFormatting.compactSummary(from: agent) ?? "0 credits")
                .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button(role: .destructive) {
              onResetAgent(id, agent["usage"] ?? agent)
            } label: {
              Label("Reset...", systemImage: "arrow.counterclockwise")
            }
            .controlSize(.small)
            .disabled(!model.founderAgentControlsAvailable || model.writing)
            .accessibilityIdentifier("reset-counter-\(id)")
          }
          .padding(.vertical, 4)
          Divider()
        }
      }
    }
    .padding(16)
    .background(.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
  }

  private func eventsCard(_ res: UsageQueryResultRecord) -> some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text("Invocation ledger").font(.headline)
        Spacer()
        Text("\(res.events.count) loaded").font(.caption).foregroundStyle(.secondary)
      }
      if res.events.isEmpty {
        Text("No invocation usage events in this date range.")
          .font(.callout).foregroundStyle(.secondary)
      } else {
        ForEach(res.events) { event in
          VStack(alignment: .leading, spacing: 6) {
            HStack {
              Text(model.name(for: event.agentID)).font(.subheadline.weight(.semibold))
              Text("· \(CreditUsageFormatting.providerLabel(event.provider))")
                .font(.caption).foregroundStyle(.secondary)
              if !event.model.isEmpty {
                Text("(\(event.model))").font(.caption).foregroundStyle(.secondary)
              }
              Spacer()
              Text("\(event.credits) credits")
                .font(.callout.weight(.semibold))
            }
            HStack(spacing: 10) {
              Text("Phase: \(event.phase)").font(.caption).foregroundStyle(.secondary)
              if !event.outcome.isEmpty {
                Text("Outcome: \(event.outcome)").font(.caption).foregroundStyle(.secondary)
              }
              Text(
                "\(CreditUsageFormatting.formatTokens(event.totalTokens)) tok (\(event.creditSource))"
              )
              .font(.caption).foregroundStyle(.secondary)
              Spacer()
              Text(
                Date(timeIntervalSince1970: TimeInterval(event.recordedAt)).formatted(
                  date: .abbreviated, time: .shortened)
              )
              .font(.caption).foregroundStyle(.secondary)
            }
            if !event.taskID.isEmpty || !event.runID.isEmpty {
              HStack(spacing: 12) {
                if !event.taskID.isEmpty { EntityLink(event.taskID) }
                if !event.runID.isEmpty { EntityLink(event.runID) }
              }
              .font(.caption)
            }
          }
          .padding(.vertical, 6)
          Divider()
        }
      }
      if res.nextCursor != nil {
        Button(loadingMore ? "Loading..." : "Load more events") {
          Task { await loadMoreEvents() }
        }
        .disabled(loadingMore)
      }
    }
    .padding(16)
    .background(.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
  }

  private func runQuery() async {
    guard model.connected, model.actor?.founder == true else { return }
    loading = true
    errorMessage = nil
    let b = bounds
    let agentFilter = model.selectedUsageAgentID
    do {
      let fetched = try await model.queryUsage(
        start: String(b.start),
        end: String(b.end),
        agentID: agentFilter,
        limit: 50)
      guard !Task.isCancelled else { return }
      result = fetched
    } catch is CancellationError {
      return
    } catch {
      errorMessage = error.localizedDescription
    }
    loading = false
  }

  private func loadMoreEvents() async {
    guard let current = result, let cursor = current.nextCursor, !loadingMore else { return }
    loadingMore = true
    let b = bounds
    do {
      let page = try await model.queryUsage(
        start: String(b.start),
        end: String(b.end),
        agentID: model.selectedUsageAgentID,
        cursor: cursor,
        limit: 50)
      var merged = current
      merged.events.append(contentsOf: page.events)
      merged.nextCursor = page.nextCursor
      result = merged
    } catch {
      errorMessage = error.localizedDescription
    }
    loadingMore = false
  }
}
