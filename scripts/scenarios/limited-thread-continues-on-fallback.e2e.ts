import { ProviderDriverKind, ProviderInstanceId } from "@t3tools/contracts/providerInstance";
import { writeFakeCli } from "@t3tools/provider-testing/fakeCli";
import { expect } from "e2e";
import * as Effect from "effect/Effect";
import * as FileSystem from "effect/FileSystem";
import * as Path from "effect/Path";

import { APP_DIR, T3_HOME } from "../e2e.config.ts";
import { makeState, rpcClient, runPromise, test, WEB } from "./t3.ts";

// A Codex that answers every turn with its usage-limit error, worded as the real one words it.
const peer = (wire: string) => `
import { createInterface } from "node:readline";

const { threadStart, turnStart } = (${wire}).responses;
if (process.argv.includes("--version")) {
  console.log("codex-cli 0.156.1");
  process.exit(0);
}
const write = (message) => console.log(JSON.stringify(message));
const clock = new Date(Date.now() + 2 * 3_600_000)
  .toLocaleTimeString("en-US", { hour: "numeric", minute: "2-digit" });
for await (const line of createInterface({ input: process.stdin })) {
  const { id, method } = JSON.parse(line);
  if (id === undefined) continue;
  const result = method === "initialize" ? {
    userAgent: "codex/0.156.1", codexHome: process.env.CODEX_HOME, platformFamily: "unix", platformOs: "linux",
  } : method === "account/read" ? { account: { type: "apiKey" }, requiresOpenaiAuth: false }
    : method === "model/list" || method === "skills/list" ? { data: [] }
    : method === "thread/start" || method === "thread/resume" ? threadStart
    : method === "turn/start" ? turnStart : undefined;
  if (result === undefined) {
    write({ id, error: { code: -32601, message: "Method not found" } });
    continue;
  }
  write({ id, result });
  if (method !== "turn/start") continue;
  const threadId = threadStart.thread.id;
  const error = {
    message: "You’ve hit your usage limit. Try again at " + clock + ".",
    codexErrorInfo: "usageLimitExceeded",
  };
  write({ method: "turn/started", params: { threadId, turn: turnStart.turn } });
  write({ method: "error", params: { threadId, turnId: turnStart.turn.id, error, willRetry: false } });
  write({ method: "turn/completed", params: { threadId, turn: { ...turnStart.turn, status: "failed", error } } });
}
`;

test(
  "A thread that reaches its usage limit continues on the fallback model",
  WEB,
  async ({ t3, app, screen }) => {
    const project = await t3.project("demo");
    const codex = ProviderInstanceId.make("codex-limited");
    const fallbackModelSelection = {
      instanceId: ProviderInstanceId.make("devReplay"),
      model: "multi-turn",
    };
    await runPromise(
      Effect.gen(function* () {
        const fs = yield* FileSystem.FileSystem;
        const path = yield* Path.Path;
        const homePath = path.join(T3_HOME, "codex-limited-home");
        yield* fs.makeDirectory(homePath, { recursive: true });
        const binaryPath = writeFakeCli({
          directory: path.join(T3_HOME, "bin"),
          name: "codex-limited",
          source: peer(
            yield* fs.readFileString(
              path.join(APP_DIR, "apps/server/src/provider/testFixtures/codexMultiAgentWire.json"),
            ),
          ),
          env: { CODEX_HOME: homePath },
        });
        const client = yield* rpcClient(T3_HOME, app.baseUrl ?? "");
        yield* client["server.updateSettings"]({
          patch: { fallbackModelSelection },
          providerInstanceMutation: {
            operation: "upsert",
            instanceId: codex,
            instance: {
              driver: ProviderDriverKind.make("codex"),
              displayName: "Codex stand-in",
              enabled: true,
              config: { setupMode: "existing", binaryPath, homePath },
            },
          },
        });
      }).pipe(Effect.scoped),
    );

    await t3.open("/settings/threads");
    const setting = screen.getByRole("switch", "Continue on another model");
    await setting.tap();
    await expect(setting).toHaveAttribute("aria-checked", "true");
    await app.screenshot("continue-on-another-model-setting");

    const started = await runPromise(
      makeState(T3_HOME).cli([
        "thread",
        "start",
        project,
        "Write the release notes for version 2.0.",
        "--title",
        "Release notes",
        "--provider",
        codex,
        "--model",
        "gpt-5.6",
        "--json",
      ]),
    );
    const { threadId } = JSON.parse(started.stdout) as { threadId: string };
    await t3.open({ threadId });
    await screen.getByText("first fixture turn complete", { exact: true }).waitFor();
    await app.screenshot("thread-continued-on-fallback");
  },
);
