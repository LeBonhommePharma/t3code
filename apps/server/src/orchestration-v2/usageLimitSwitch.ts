import { CommandId, MessageId, type ProjectId } from "@t3tools/contracts/baseSchemas";
import type { ModelSelection } from "@t3tools/contracts/modelSelection";
import type {
  OrchestrationV2Command,
  OrchestrationV2Run,
  OrchestrationV2TurnItem,
} from "@t3tools/contracts/orchestrationV2";
import type { ServerProvider } from "@t3tools/contracts/server";
import type { ServerSettings } from "@t3tools/contracts/settings";
import { replaceHiddenModel } from "@t3tools/shared/listedModels";
import { latestRootProviderFailure, runRanAfter } from "@t3tools/shared/orchestrationV2ThreadError";
import { resolveProjectSettings } from "@t3tools/shared/projectSettings";
import { canStartOnSelection, exhaustedUsageWindow } from "@t3tools/shared/usageLimits";
import * as DateTime from "effect/DateTime";
import { explicitlyRequested } from "./LimitRecoveryRequest.ts";
import type * as ProjectionStore from "./ProjectionStore.ts";
import { MAX_OVERDUE_ARM_MS } from "./usageLimitRecovery.ts";

/** Whether a limited thread may continue on any model without the user asking for it there. */
export function maySwitchLimitedThread(
  thread: ProjectionStore.ProjectionLimitRecoveryCandidate,
  nowMs: number,
): boolean {
  const endedMs = DateTime.toEpochMillis(thread.latestRunCompletedAt ?? thread.updatedAt);
  const resetMs = Date.parse(thread.usageLimitResetAt ?? "");
  const recovery =
    thread.limitRecovery?.runId === thread.latestRunId ? thread.limitRecovery : undefined;
  const snoozedUntilMs =
    thread.snoozedUntil == null ? null : DateTime.toEpochMillis(thread.snoozedUntil);
  return (
    thread.latestRunId !== null &&
    thread.archivedAt === null &&
    thread.settledOverride !== "settled" &&
    // "Snooze until limits reset" only hides the wait; another model can end it sooner.
    (snoozedUntilMs === null ||
      snoozedUntilMs <= nowMs ||
      (recovery?.snooze === true && snoozedUntilMs === Date.parse(recovery.resetAt))) &&
    // A parent agent or workflow hears about the limit and picks what runs next.
    !thread.lineage.workflowStep &&
    thread.lineage.relationshipToParent !== "subagent" &&
    // Turning the setting on must not restart work abandoned after an old limit.
    nowMs - (resetMs > endedMs ? resetMs : endedMs) <= MAX_OVERDUE_ARM_MS &&
    // The user chose to wait for the reset, or cancelled the resume. Waking the thread is neither.
    (recovery == null ||
      (!explicitlyRequested(recovery) &&
        (explicitlyRequested({ requestId: recovery.requestId })
          ? recovery.autoResume && !recovery.snooze
          : recovery.autoResume || recovery.snooze === true)))
  );
}

/** The thread's limits that still hold. One without a later reset holds for a day. */
function activeLimits(
  runs: ReadonlyArray<OrchestrationV2Run>,
  turnItems: ReadonlyArray<OrchestrationV2TurnItem>,
  nowMs: number,
) {
  return runs.filter((run) => {
    const failure = latestRootProviderFailure(run, turnItems);
    if (failure?.class !== "usage_limit") return false;
    const endedMs = DateTime.toEpochMillis(run.completedAt ?? run.requestedAt);
    const resetMs = Date.parse(failure.resetAt ?? "");
    return (
      (resetMs > endedMs ? resetMs : endedMs + MAX_OVERDUE_ARM_MS) > nowMs &&
      // A turn that ran on the same model since shows the limit ended early.
      !runs.some(
        (later) =>
          later.providerInstanceId === run.providerInstanceId &&
          later.modelSelection.model === run.modelSelection.model &&
          later.status === "completed" &&
          runRanAfter(later, run),
      )
    );
  });
}

/**
 * The model a limited thread can continue on now: the fallback, then the default. The provider's
 * own report can lag behind a limit this thread just hit, so the thread's runs count too.
 */
export function limitSwitchSelection(input: {
  /** The run the limit stopped. */
  readonly run: OrchestrationV2Run;
  readonly projectId: ProjectId;
  readonly runs: ReadonlyArray<OrchestrationV2Run>;
  readonly turnItems: ReadonlyArray<OrchestrationV2TurnItem>;
  readonly settings: ServerSettings;
  readonly providers: ReadonlyArray<ServerProvider>;
  readonly nowMs: number;
}): ModelSelection | null {
  const { projectId, runs, providers, nowMs } = input;
  const { settings } = resolveProjectSettings(input.settings, projectId);
  const providerOf = (instanceId: string) =>
    providers.find((provider) => provider.instanceId === instanceId);
  const limits = activeLimits(runs, input.turnItems, nowMs);
  // Once its own limit ends, the thread resumes where it was instead of moving.
  if (!limits.some(({ id }) => id === input.run.id)) return null;
  for (const saved of [
    settings.fallbackModelSelection,
    // With no default set, go back to the model the thread started on.
    settings.defaultModelSelection ?? runs[0]?.modelSelection ?? null,
  ]) {
    const selection = replaceHiddenModel({ settings, providers }, projectId, saved);
    if (
      selection === null ||
      // The replacement for a hidden model can be another provider's, which nobody chose.
      selection.instanceId !== saved?.instanceId ||
      !canStartOnSelection({ selection, providers, now: nowMs, settings, projectId })
    )
      continue;
    const provider = providerOf(selection.instanceId);
    const limited = limits.some(({ providerInstanceId, modelSelection: { model } }) => {
      // Another model of the same account helps only when the limit is known to be one model's.
      if (providerInstanceId === selection.instanceId)
        return model === selection.model || !exhaustedUsageWindow(provider, nowMs, model);
      // Rotating through accounts of one provider risks the user's accounts; see docs/user/faq.md.
      // An account removed since could have been any provider's.
      const driver = providerOf(providerInstanceId)?.driver;
      return driver === undefined || driver === provider?.driver;
    });
    if (!limited) return selection;
  }
  return null;
}

export function limitSwitchCommand(
  run: Pick<OrchestrationV2Run, "id" | "threadId">,
  modelSelection: ModelSelection,
): Extract<OrchestrationV2Command, { readonly type: "message.dispatch" }> {
  const id = `limit-switch:${run.threadId}:${run.id}:${modelSelection.instanceId}`;
  return {
    type: "message.dispatch",
    commandId: CommandId.make(id),
    messageId: MessageId.make(id),
    threadId: run.threadId,
    manualContinuationOfRunId: run.id,
    modelSelection,
    text: "Continue where you left off.",
    attachments: [],
    dispatchMode: { type: "start_immediately" },
    createdBy: "agent",
    creationSource: "server",
  };
}
