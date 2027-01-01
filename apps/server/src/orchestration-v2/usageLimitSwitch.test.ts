import { assert, describe, it } from "@effect/vitest";
import { CommandId, MessageId, ProjectId, ThreadId } from "@t3tools/contracts/baseSchemas";
import type { OrchestrationV2DomainEvent } from "@t3tools/contracts/orchestrationV2";
import { ProviderDriverKind, ProviderInstanceId } from "@t3tools/contracts/providerInstance";
import type { ServerProvider } from "@t3tools/contracts/server";
import { DEFAULT_SERVER_SETTINGS, type ServerSettings } from "@t3tools/contracts/settings";
import { checkpointWorkspace } from "@t3tools/provider-testing/replayWorkspace";
import * as DateTime from "effect/DateTime";
import * as Effect from "effect/Effect";
import * as Fiber from "effect/Fiber";
import * as Layer from "effect/Layer";
import * as Queue from "effect/Queue";
import * as Stream from "effect/Stream";
import * as TestClock from "effect/testing/TestClock";

import * as McpToolkitSupport from "../../testkit/McpToolkitSupport.ts";
import * as ProviderRegistry from "../provider/ProviderRegistry.ts";
import * as Scheduler from "../scheduling/Scheduler.ts";
import { ClaudeProviderCapabilities } from "./Adapters/ClaudeAdapter.ts";
import * as EffectWorker from "./EffectWorker.ts";
import * as EventSink from "./EventSink.ts";
import * as Orchestrator from "./Orchestrator.ts";
import * as ProviderAdapterRegistry from "./ProviderAdapterRegistry.ts";
import * as UsageLimitRecoveryWorker from "./UsageLimitRecoveryWorker.ts";
import { limitSwitchCommand, limitSwitchSelection } from "./usageLimitSwitch.ts";

const agent = (id: string, driver: string, model: string) => ({
  driver: ProviderDriverKind.make(driver),
  selection: { instanceId: ProviderInstanceId.make(id), model },
});
const claude = agent("claude", "claudeAgent", "claude-test");
const claudeWork = agent("claude_work", "claudeAgent", "claude-test");
const codex = agent("codex", "codex", "gpt-test");
const gemini = agent("antigravity", "antigravity", "gemini-test");
const geminiOut: ServerProvider["usageLimits"] = {
  checkedAt: "1970-01-01T00:00:00.000Z",
  windows: [{ id: "gemini-weekly", kind: "weekly", label: "Gemini", usedPercent: 100 }],
};

// Ready agents that report no quota, as several do: only the thread's own failures show a limit.
const readyProvider = ({ driver, selection }: ReturnType<typeof agent>): ServerProvider => ({
  instanceId: selection.instanceId,
  driver,
  enabled: true,
  installed: true,
  version: null,
  status: "ready",
  auth: { status: "authenticated" },
  checkedAt: "1970-01-01T00:00:00.000Z",
  models: [],
  slashCommands: [],
  skills: [],
  ...(selection.instanceId === gemini.selection.instanceId ? { usageLimits: geminiOut } : {}),
});

/** A thread started on Claude unless told otherwise, with the worker's sweep run by hand. */
const limitedThread = Effect.fn("test.limitedThread")(function* (options: {
  readonly starts?: ReturnType<typeof agent>;
  readonly fallback: ReturnType<typeof agent>;
  readonly default?: ReturnType<typeof agent> | null;
  readonly enabled?: boolean;
  readonly snooze?: boolean;
}) {
  const threadId = ThreadId.make("thread:limit-switch");
  const cwd = yield* checkpointWorkspace("limit-switch");
  const turns: Array<McpToolkitSupport.ScriptedStartedTurn> = [];
  const agents = [claude, claudeWork, codex, gemini];
  const sweeps: Array<Effect.Effect<void>> = [];
  const context = yield* Layer.build(
    UsageLimitRecoveryWorker.layer.pipe(
      Layer.provide(
        Layer.succeed(Scheduler.Scheduler, {
          register: <E, R>(_name: string, work: Effect.Effect<void, E, R>) =>
            Effect.map(Effect.context<R>(), (services) => {
              sweeps.push(work.pipe(Effect.provideContext(services), Effect.orDie));
            }),
        }),
      ),
      Layer.provideMerge(
        McpToolkitSupport.makeMcpTestBaseLayer({
          prefix: "t3-limit-switch-",
          name: "limit-switch",
          adapterRegistry: ProviderAdapterRegistry.layerFromAdapters(
            agents.map(({ driver, selection }) =>
              McpToolkitSupport.makeScriptedProviderAdapter({
                instanceId: selection.instanceId,
                driver,
                model: selection.model,
                cwd,
                capabilities: ClaudeProviderCapabilities,
                turns,
              }),
            ),
          ),
          providerRegistry: Layer.effect(
            ProviderRegistry.ProviderRegistry,
            Effect.map(ProviderRegistry.ProviderRegistry, (registry) => ({
              ...registry,
              getProviders: Effect.succeed(agents.map(readyProvider)),
            })),
          ).pipe(Layer.provide(ProviderRegistry.layerEmpty)),
          settings: {
            switchLimitedThreads: options.enabled ?? true,
            snoozeLimitedThreads: options.snooze ?? false,
            providerInstances: Object.fromEntries(
              agents.map((entry) => [
                entry.selection.instanceId,
                // Antigravity is off until it is turned on.
                { driver: entry.driver, ...(entry === options.starts ? { enabled: true } : {}) },
              ]),
            ),
            defaultModelSelection:
              options.default === null ? null : (options.default ?? claude).selection,
            fallbackModelSelection: options.fallback.selection,
          },
        }),
      ),
    ),
  );
  return yield* Effect.gen(function* () {
    const orchestrator = yield* Orchestrator.OrchestratorV2;
    const worker = yield* EffectWorker.OrchestrationEffectWorkerV2;
    const eventSink = yield* EventSink.EventSinkV2;
    const projection = orchestrator.getThreadProjection(threadId);
    const until = Effect.fn("test.until")(function* <E>(
      predicate: (event: OrchestrationV2DomainEvent) => boolean,
      act: Effect.Effect<unknown, E>,
    ) {
      const after = yield* eventSink.latestSequence();
      const seen = yield* orchestrator
        .streamDomainEventsFrom(after)
        .pipe(Stream.filter(predicate), Stream.take(1), Stream.runDrain, Effect.forkScoped);
      yield* act;
      yield* worker.drain();
      yield* Fiber.join(seen);
      yield* worker.drain();
    });
    const sweep = Effect.suspend(() => sweeps[0]!).pipe(Effect.andThen(worker.drain()));
    /** Runs `act` and returns the turn it starts. */
    const startsTurn = Effect.fn("test.startsTurn")(function* <E>(act: Effect.Effect<unknown, E>) {
      yield* until(
        (event) => event.type === "provider-turn.updated" && event.payload.status === "running",
        act,
      );
      return turns.at(-1)!.turn;
    });
    const hitLimit = Effect.fn("test.hitLimit")(function* (resetsIn: number | null) {
      const { turn, events } = turns.at(-1)!;
      const providerTurn = (yield* projection).providerTurns.find(
        ({ runAttemptId }) => runAttemptId === turn.attemptId,
      )!;
      const now = yield* DateTime.now;
      yield* until(
        (event) => event.type === "run.updated" && event.payload.status === "failed",
        Queue.offer(events, {
          type: "turn.terminal",
          driver: turn.providerThread.driver,
          providerThreadId: providerTurn.providerThreadId,
          providerTurnId: providerTurn.id,
          runOrdinal: turn.runOrdinal,
          failureItemOrdinal: 1,
          status: "failed",
          threadDisposition: "reusable",
          failure: {
            class: "usage_limit",
            message: "Usage limit reached.",
            code: null,
            retryable: null,
            resetAt:
              resetsIn === null
                ? null
                : DateTime.formatIso(DateTime.add(now, { minutes: resetsIn })),
          },
        }),
      );
    });
    yield* orchestrator.dispatch({
      type: "thread.create",
      commandId: CommandId.make("create"),
      threadId,
      projectId: ProjectId.make("project:limit-switch"),
      title: "Fix the leak",
      modelSelection: (options.starts ?? claude).selection,
      runtimeMode: "full-access",
      interactionMode: "default",
      branch: null,
      worktreePath: cwd,
      createdBy: "user",
      creationSource: "web",
    });
    yield* startsTurn(
      orchestrator.dispatch({
        type: "message.dispatch",
        commandId: CommandId.make("send"),
        threadId,
        messageId: MessageId.make("message:send"),
        text: "Fix the leak in cache.ts",
        attachments: [],
        dispatchMode: { type: "start_immediately" },
        createdBy: "user",
        creationSource: "web",
      }),
    );
    const instances = Effect.map(projection, ({ runs }) =>
      runs.map(({ providerInstanceId }) => providerInstanceId),
    );
    return { orchestrator, threadId, projection, instances, startsTurn, hitLimit, sweep };
  }).pipe(Effect.provideContext(context));
});

describe("switching limited threads", () => {
  it.effect("continues on the fallback, then on the default once its limit resets", () =>
    Effect.gen(function* () {
      const thread = yield* limitedThread({ fallback: codex });
      yield* thread.hitLimit(60);
      const continued = yield* thread.startsTurn(thread.sweep);
      assert.deepEqual(continued.modelSelection, codex.selection);
      // The next agent is told what the limited one was asked.
      assert.include(continued.message.text, "Fix the leak in cache.ts");

      // Both agents are out, so the thread waits instead of trying either again.
      yield* thread.hitLimit(300);
      yield* thread.sweep;
      assert.deepEqual(yield* thread.instances, ["claude", "codex"]);

      yield* TestClock.adjust("61 minutes");
      yield* thread.startsTurn(thread.sweep);
      assert.deepEqual(yield* thread.instances, ["claude", "codex", "claude"]);
      assert.deepEqual((yield* thread.projection).thread.modelSelection, claude.selection);
    }),
  );

  it.effect.each([
    { name: "the fallback resets before the default", limits: [60, 30], wait: "31 minutes" },
    { name: "both limits last over a day", limits: [1680, 1500], wait: "1501 minutes" },
  ] as const)("continues on the fallback when $name", ({ limits, wait }) =>
    Effect.gen(function* () {
      const thread = yield* limitedThread({ fallback: codex });
      yield* thread.hitLimit(limits[0]);
      yield* thread.startsTurn(thread.sweep);
      yield* thread.hitLimit(limits[1]);
      yield* thread.sweep;
      assert.deepEqual(yield* thread.instances, ["claude", "codex"]);

      yield* TestClock.adjust(wait);
      yield* thread.startsTurn(thread.sweep);
      assert.deepEqual(yield* thread.instances, ["claude", "codex", "codex"]);
    }),
  );

  it.effect("goes back to the model it started on when no default is set", () =>
    Effect.gen(function* () {
      const thread = yield* limitedThread({ fallback: codex, default: null });
      yield* thread.hitLimit(60);
      yield* thread.startsTurn(thread.sweep);
      yield* thread.hitLimit(300);
      yield* TestClock.adjust("61 minutes");
      yield* thread.startsTurn(thread.sweep);
      assert.deepEqual(yield* thread.instances, ["claude", "codex", "claude"]);
    }),
  );

  it.effect("picks only what the user chose, and never an account it cannot tell apart", () =>
    Effect.gen(function* () {
      const thread = yield* limitedThread({ fallback: codex });
      yield* thread.hitLimit(60);
      const { runs, turnItems } = yield* thread.projection;
      const select = (
        agents: ReadonlyArray<ReturnType<typeof agent>>,
        settings: Partial<ServerSettings>,
      ) =>
        limitSwitchSelection({
          run: runs[0]!,
          runs,
          turnItems,
          projectId: ProjectId.make("project:limit-switch"),
          providers: agents.map((entry) => ({
            ...readyProvider(entry),
            models: [
              { slug: entry.selection.model, name: "Test", isCustom: false, capabilities: null },
            ],
          })),
          settings: {
            ...DEFAULT_SERVER_SETTINGS,
            providerInstances: {
              [gemini.selection.instanceId]: { driver: gemini.driver, enabled: true },
            },
            ...settings,
          },
          nowMs: 0,
        });
      const fallbackModelSelection = codex.selection;
      assert.deepEqual(select([codex, gemini], { fallbackModelSelection }), null);
      assert.deepEqual(
        select([claude, codex, gemini], { fallbackModelSelection }),
        codex.selection,
      );
      const hidden = { hiddenModels: [codex.selection.model], modelOrder: [] };
      assert.isNull(
        select([claude, codex, gemini], {
          fallbackModelSelection,
          providerModelPreferences: { [codex.selection.instanceId]: hidden },
        }),
      );
    }),
  );

  it.effect("does not try again once the user stops the switch", () =>
    Effect.gen(function* () {
      const thread = yield* limitedThread({ fallback: codex });
      yield* thread.hitLimit(60);
      const [source] = (yield* thread.projection).runs;
      yield* thread.orchestrator.dispatch(limitSwitchCommand(source!, codex.selection));
      yield* thread.orchestrator.dispatch({
        type: "run.interrupt",
        commandId: CommandId.make("stop"),
        threadId: thread.threadId,
        runId: (yield* thread.projection).runs.at(-1)!.id,
      });
      yield* thread.sweep;
      const { runs, thread: stopped } = yield* thread.projection;
      assert.deepEqual(
        runs.map(({ status }) => status),
        ["failed", "interrupted"],
      );
      assert.isNotTrue(stopped.limitRecovery?.autoResume);
    }),
  );

  it.effect("asks an agent that cannot resume by itself to continue on its other model", () =>
    Effect.gen(function* () {
      const other = agent("antigravity", "antigravity", "claude-test");
      const thread = yield* limitedThread({ starts: gemini, fallback: other });
      yield* thread.hitLimit(60);
      const continued = yield* thread.startsTurn(thread.sweep);
      assert.deepEqual(continued.modelSelection, other.selection);
      assert.include(continued.message.text, "Continue where you left off.");
    }),
  );

  it.effect("resumes on its own model once that limit ends, unless it ended over a day ago", () =>
    Effect.gen(function* () {
      const thread = yield* limitedThread({ fallback: claudeWork, default: claudeWork });
      yield* thread.hitLimit(60);
      yield* thread.sweep;
      yield* TestClock.adjust("61 minutes");
      yield* thread.startsTurn(thread.sweep);
      assert.deepEqual(yield* thread.instances, ["claude", "claude"]);
      const { runs } = yield* thread.projection;
      assert.strictEqual(runs[1]!.usageLimitContinuationOfRunId, runs[0]!.id);

      yield* thread.hitLimit(60);
      yield* TestClock.adjust("26 hours");
      yield* thread.sweep;
      assert.deepEqual(yield* thread.instances, ["claude", "claude"]);
    }),
  );

  it.effect("wakes a thread snoozed until its own reset when the other agent resets first", () =>
    Effect.gen(function* () {
      const thread = yield* limitedThread({ fallback: codex, snooze: true });
      yield* thread.hitLimit(60);
      yield* thread.startsTurn(thread.sweep);
      yield* thread.hitLimit(300);
      yield* thread.sweep;
      assert.isNotNull((yield* thread.projection).thread.snoozedUntil);

      yield* TestClock.adjust("61 minutes");
      yield* thread.startsTurn(thread.sweep);
      const { runs, thread: continued } = yield* thread.projection;
      assert.strictEqual(runs.at(-1)!.providerInstanceId, "claude");
      assert.isNull(continued.snoozedUntil);
    }),
  );

  it.effect("waits after a limit with no reset time came from both agents", () =>
    Effect.gen(function* () {
      const thread = yield* limitedThread({ fallback: codex });
      yield* thread.hitLimit(null);
      yield* thread.startsTurn(thread.sweep);
      yield* thread.hitLimit(null);
      yield* TestClock.adjust("2 hours");
      yield* thread.sweep;
      assert.deepEqual(yield* thread.instances, ["claude", "codex"]);
    }),
  );

  it.effect.each([
    { name: "while the setting is off", fallback: codex, enabled: false },
    // docs/user/faq.md: no automatic switching between accounts of one provider.
    { name: "to another account of the same provider", fallback: claudeWork },
  ])("does not switch $name", (options) =>
    Effect.gen(function* () {
      const thread = yield* limitedThread(options);
      yield* thread.hitLimit(60);
      yield* thread.sweep;
      assert.deepEqual(yield* thread.instances, ["claude"]);
    }),
  );

  it.effect.each([
    { choice: "to resume at the reset", recovery: { autoResume: true } },
    { choice: "not to resume", recovery: { autoResume: false } },
    { choice: "to snooze until the reset", recovery: { snooze: true } },
    { choice: "to stop resuming but stay snoozed", recovery: { autoResume: false, snooze: true } },
  ])("leaves a thread the user told $choice", ({ recovery }) =>
    Effect.gen(function* () {
      const thread = yield* limitedThread({ fallback: codex });
      yield* thread.hitLimit(60);
      const { runs, turnItems } = yield* thread.projection;
      const error = turnItems.find((item) => item.type === "error")!;
      yield* thread.orchestrator.dispatch({
        type: "thread.metadata.update",
        commandId: CommandId.make("choose"),
        threadId: thread.threadId,
        limitRecovery: { runId: runs[0]!.id, resetAt: error.failure.resetAt!, ...recovery },
      });
      yield* thread.sweep;
      assert.deepEqual(yield* thread.instances, ["claude"]);

      // A sweep that read the thread before the choice was made cannot override it.
      yield* thread.orchestrator
        .dispatch(limitSwitchCommand(runs[0]!, codex.selection))
        .pipe(Effect.flip);
      assert.deepEqual(yield* thread.instances, ["claude"]);
    }),
  );
});
