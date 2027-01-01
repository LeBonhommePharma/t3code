// oxlint-disable effecttsgo/node-builtin-import, effecttsgo/global-console, effecttsgo/global-timers, effecttsgo/global-date -- standalone check, no Effect runtime
// Opens a packaged app on this Mac's own T3 data, as its owner would, and reports what it shows.
//   node open-app.ts --executable <path> --name <label> [--switch on] [--expect-switch true|false] [--hold <file>]
import * as NodeChildProcess from "node:child_process";
import * as NodeFS from "node:fs";
import * as NodePath from "node:path";
import * as NodeTimersPromises from "node:timers/promises";
import * as NodeUtil from "node:util";
import { chromium, type Browser, type Page } from "playwright-core";

const { values } = NodeUtil.parseArgs({
  options: {
    executable: { type: "string" },
    name: { type: "string" },
    out: { type: "string", default: "shots" },
    switch: { type: "string" },
    "expect-switch": { type: "string" },
    hold: { type: "string" },
  },
});
const { executable, name } = values;
if (!executable || !name) throw new Error("--executable and --name are required");
const THREAD = "Release launch check";
const MESSAGE = "The release opens and shows this thread.";
const LIMIT = 40_000;
NodeFS.mkdirSync(values.out, { recursive: true });
const shot = (suffix: string) => NodePath.join(values.out, `${name}${suffix}.png`);
const screen = (suffix: string) =>
  NodeChildProcess.spawnSync("screencapture", ["-x", shot(`${suffix}-screen`)], { timeout: 10_000 });

const child = NodeChildProcess.spawn(executable, ["--remote-debugging-port=0"], {
  stdio: ["ignore", "ignore", "pipe"],
  env: { ...process.env, T3CODE_TELEMETRY_ENABLED: "false" },
});
let output = "";
const endpoint = new Promise<string>((resolve, reject) => {
  const timer = setTimeout(() => reject(new Error("no DevTools within the limit")), LIMIT);
  child.stderr.on("data", (chunk: Buffer) => {
    output += chunk.toString();
    const match = /DevTools listening on (ws:\/\/\S+)/.exec(output);
    if (match?.[1]) {
      clearTimeout(timer);
      resolve(match[1]);
    }
  });
  child.once("exit", (code, signal) => reject(new Error(`exited early: ${code} ${signal}`)));
});

let browser: Browser | undefined;
let page: Page | undefined;
let step = "starting";
const visibleText = async () =>
  (
    (await Promise.race([
      page?.evaluate(() => document.body.innerText).catch(() => ""),
      NodeTimersPromises.setTimeout(4_000, "(no answer: the app is waiting on something)"),
    ])) ?? ""
  )
    .replace(/\s+/g, " ")
    .slice(0, 900);
try {
  browser = await chromium.connectOverCDP(await endpoint, { timeout: LIMIT });
  const context = browser.contexts()[0];
  if (!context) throw new Error("no window context");
  step = "waiting for a window";
  page = context.pages()[0] ?? (await context.waitForEvent("page", { timeout: LIMIT }));
  step = "waiting for the thread in the sidebar";
  await page.locator("li[data-thread-item]", { hasText: THREAD }).waitFor({ timeout: LIMIT });
  await page.locator("li[data-thread-item]", { hasText: THREAD }).click();
  await page.getByText(MESSAGE).waitFor({ timeout: LIMIT });
  await page.screenshot({ path: shot("-thread") });
  console.log(`${name}: opened, shows the thread`);

  step = "opening Settings > Threads";
  await page.evaluate(() => {
    location.hash = "#/settings/threads";
  });
  const toggle = page.getByRole("switch", { name: "Continue on another model" });
  await page.getByText("Resume after usage limits", { exact: true }).first().waitFor({ timeout: LIMIT });
  const present = (await toggle.count()) > 0;
  console.log(`${name}: the switch is ${present ? "there" : "not there"}`);
  if (values["expect-switch"] !== undefined && String(present) !== values["expect-switch"])
    throw new Error(`expected the switch there: ${values["expect-switch"]}`);
  if (present) {
    await toggle.scrollIntoViewIfNeeded();
    console.log(`${name}: it reads ${await toggle.getAttribute("aria-checked")}`);
    if (values.switch === "on") {
      if ((await toggle.getAttribute("aria-checked")) !== "true") await toggle.click();
      await page.waitForFunction(
        () =>
          document
            .querySelector('[role="switch"][aria-label="Continue on another model"]')
            ?.getAttribute("aria-checked") === "true",
        undefined,
        { timeout: 10_000 },
      );
      console.log(`${name}: turned on`);
      await NodeTimersPromises.setTimeout(1_500);
    }
  }
  await page.screenshot({ path: shot("-settings") });

  step = "opening Settings > About";
  await page.evaluate(() => {
    location.hash = "#/settings/about";
  });
  await NodeTimersPromises.setTimeout(2_500);
  await page.screenshot({ path: shot("-about") });
  screen("");
  if (values.hold !== undefined) {
    NodeFS.writeFileSync(values.hold, String(child.pid));
    console.log(`${name}: staying open`);
    while (NodeFS.existsSync(values.hold)) await NodeTimersPromises.setTimeout(500);
  }
} catch (error) {
  console.log(`${name}: FAILED while ${step}: ${error instanceof Error ? error.message.split("\n")[0] : error}`);
  console.log(`${name}: the window says: ${await visibleText()}`);
  await page?.screenshot({ path: shot("-failed"), timeout: 5_000 }).catch(() => undefined);
  screen("-failed");
  console.log(output.split("\n").slice(-12).join("\n"));
  process.exitCode = 1;
} finally {
  const exited = new Promise((resolve) => child.once("exit", resolve));
  if (child.exitCode === null && child.signalCode === null) {
    child.kill("SIGTERM");
    await Promise.race([exited, NodeTimersPromises.setTimeout(12_000, undefined, { ref: false })]);
    if (child.exitCode === null && child.signalCode === null) child.kill("SIGKILL");
  }
  await Promise.race([
    browser?.close().catch(() => undefined),
    NodeTimersPromises.setTimeout(3_000, undefined, { ref: false }),
  ]);
}
process.exit();
