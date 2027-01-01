import * as DateTime from "effect/DateTime";
import * as Effect from "effect/Effect";
import * as Layer from "effect/Layer";
import * as Stream from "effect/Stream";
import type { CommandId, ThreadId } from "@t3tools/contracts/baseSchemas";
import type { OrchestrationV2DomainEvent } from "@t3tools/contracts/orchestrationV2";
import type { ServerSettings as ServerSettingsValues } from "@t3tools/contracts/settings";
import * as DueHint from "../scheduling/DueHint.ts";
import * as Scheduler from "../scheduling/Scheduler.ts";
import { forkParked } from "../serverActivation.ts";
import * as ProviderRegistry from "../provider/ProviderRegistry.ts";
import * as ServerSettings from "../serverSettings.ts";
import * as ProjectionStore from "./ProjectionStore.ts";
import * as Orchestrator from "./Orchestrator.ts";
import * as ThreadManagement from "./ThreadManagementService.ts";
import { routineSpan } from "@t3tools/shared/observability";
import { limitRecoveryCommand, MAX_OVERDUE_ARM_MS } from "./usageLimitRecovery.ts";
import {
  limitSwitchCommand,
  limitSwitchSelection,
  maySwitchLimitedThread,
} from "./usageLimitSwitch.ts";

// A fallback's own reset changes nothing in the thread waiting for it, so look again while one waits.
const SWITCH_RECHECK_MS = 60_000;

// Events that can make a thread a candidate or change its command; streaming items cannot.
const affectsLimitRecovery = (event: OrchestrationV2DomainEvent) =>
  event.type.startsWith("thread.") ||
  event.type === "run.created" ||
  event.type === "run.updated" ||
  event.type === "runtime-request.updated" ||
  event.type.startsWith("provider-session.") ||
  (event.type === "turn-item.updated" && event.payload.type === "error");

const makeSweep = Effect.gen(function* () {
  const projections = yield* ProjectionStore.ProjectionStoreV2;
  const threads = yield* ThreadManagement.ThreadManagementService;
  const orchestrator = yield* Orchestrator.OrchestratorV2;
  const settings = yield* ServerSettings.ServerSettingsService;
  const registry = yield* ProviderRegistry.ProviderRegistry;
  const due = DueHint.make();
  /** Switches the provider refused. Each is tried once, so a thread cannot fail on every tick. */
  const refused = new Set<CommandId>();
  yield* forkParked(
    Stream.runForEach(orchestrator.streamReactorEvents("withTurnItems"), (event) =>
      affectsLimitRecovery(event) ? due.invalidate : Effect.void,
    ),
  );
  yield* forkParked(Stream.runForEach(settings.streamChanges, () => due.invalidate));

  /** Continues limited threads on a model that has usage left; returns those still waiting for one. */
  const switchLimitedThreads = Effect.fn("UsageLimitRecoveryWorker.switchLimitedThreads")(
    function* (now: DateTime.Utc, preferences: ServerSettingsValues) {
      const nowMs = DateTime.toEpochMillis(now);
      const limited = yield* projections.getLimitRecoveryCandidates({
        // A limit that ended while its thread was snoozed still leaves that thread waiting.
        now: DateTime.subtract(now, { milliseconds: MAX_OVERDUE_ARM_MS }),
        autoResume: false,
        snooze: false,
        activeLimitsOnly: true,
      });
      const stopped = limited.filter((thread) => maySwitchLimitedThread(thread, nowMs));
      const waiting = new Set<ThreadId>();
      let switched = false;
      if (stopped.length === 0) return { switched, waiting };
      const providers = yield* registry.getProviders;
      for (const candidate of stopped) {
        yield* Effect.gen(function* () {
          const { thread, runs, turnItems, runtimeRequests } = yield* projections.getThreadRecords(
            candidate.id,
            ["runs", "turnItems", "runtimeRequests"],
            { turnItemTypes: ["error"] },
          );
          // The thread moved to another computer, whose server sweeps it.
          if (thread.handoff?.state === "departing" || thread.handoff?.state === "departed") return;
          const run = runs.find(({ id }) => id === candidate.latestRunId);
          // A continuation that never ran was stopped before it started.
          if (
            run === undefined ||
            runs.some(({ manualContinuationOfRunId }) => manualContinuationOfRunId === run.id)
          )
            return;
          waiting.add(thread.id);
          if (runtimeRequests.some(({ status }) => status === "pending")) return;
          const selection = limitSwitchSelection({
            run,
            projectId: thread.projectId,
            runs,
            turnItems,
            settings: preferences,
            providers,
            nowMs,
          });
          if (selection === null) return;
          const command = limitSwitchCommand(run, selection);
          // A Stop pressed as the limit landed still stops the thread.
          if (
            refused.has(command.commandId) ||
            (yield* projections.hasRunInterruptRequest(thread.id, run.id))
          )
            return;
          refused.add(command.commandId);
          yield* threads.dispatch(command);
          refused.delete(command.commandId);
          waiting.delete(thread.id);
          switched = true;
        }).pipe(
          Effect.catchCause((cause) =>
            Effect.logWarning("orchestration-v2.limit-switch.failed", {
              threadId: candidate.id,
              cause,
            }),
          ),
        );
      }
      return { switched, waiting };
    },
  );

  return Effect.fn("UsageLimitRecoveryWorker.sweep", { attributes: routineSpan })(function* () {
    const now = yield* DateTime.now;
    const nowMs = DateTime.toEpochMillis(now);
    if (yield* due.isIdle(nowMs)) return;
    const readVersion = yield* due.version;
    const preferences = yield* settings.getSettings;
    const { switched, waiting } = preferences.switchLimitedThreads
      ? yield* switchLimitedThreads(now, preferences)
      : { switched: false, waiting: new Set<ThreadId>() };
    const candidates = yield* projections.getLimitRecoveryCandidates({
      now,
      autoResume: preferences.autoResumeLimitedThreads || waiting.size > 0,
      snooze: preferences.snoozeLimitedThreads,
    });
    let acted = switched;
    for (const thread of candidates) {
      const command = limitRecoveryCommand(
        thread,
        // Waiting for another model includes waiting for the thread's own to reset.
        preferences.autoResumeLimitedThreads || waiting.has(thread.id),
        nowMs,
        preferences.snoozeLimitedThreads,
      );
      if (command === null) continue;
      acted = true;
      yield* Effect.gen(function* () {
        if (command.type === "thread.metadata.update" && command.limitRecovery != null) {
          yield* orchestrator.autoArmLimitRecovery({
            commandId: command.commandId,
            threadId: command.threadId,
            limitRecovery: command.limitRecovery,
          });
        } else {
          yield* threads.dispatch(command);
        }
      }).pipe(
        Effect.catchCause((cause) =>
          Effect.logWarning("orchestration-v2.limit-recovery.dispatch-failed", {
            threadId: thread.id,
            cause,
          }),
        ),
      );
    }
    // A sweep that acted, or failed to, re-checks on the next tick.
    if (acted) return;
    const wakeAt = yield* projections.getLimitRecoveryWakeAt(now);
    yield* due.record(
      readVersion,
      Math.min(wakeAt ?? Infinity, waiting.size > 0 ? nowMs + SWITCH_RECHECK_MS : Infinity),
      nowMs,
    );
  });
});

export const layer = Layer.effectDiscard(
  Effect.gen(function* () {
    const sweep = yield* makeSweep;
    const scheduler = yield* Scheduler.Scheduler;
    yield* scheduler.register("usage-limit-recovery", sweep());
  }),
);
