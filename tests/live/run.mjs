// The live journey: starts the pinned engine's local world, born with its clock paused, and connects
// the add-on to it headless with the player credential (tests/live/journey.gd), which round-trips a
// Say and an Influence and then prints a marker line with its revision and simulation time. On the
// marker, this script checks that the player is refused the clock advance, advances the clock one
// simulated day with the owner credential through the ready line's `clock.advance`, and writes the
// advanced revision to the file at CLOCKGROVE_ADVANCED_FILE; the Godot side passes once the add-on
// has received at least one patch and converged to that revision. Then it stops the world with
// SIGTERM and checks that it exits 0. Needs `bash scripts/clockgrove.sh fetch` and the engine's
// PostgreSQL toolchain (`bash scripts/clockgrove.sh toolchain postgresql pgvector`).
//   node tests/live/run.mjs
// The world's ready line carries credentials: it is parsed, never printed. The owner credential
// stays in this script and is never given to Godot.
import { spawn } from "node:child_process";
import { once } from "node:events";
import { mkdtemp, rename, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import path from "node:path";
import { createInterface } from "node:readline";
import { fileURLToPath } from "node:url";

const ONE_DAY_MS = 86_400_000n;
const ADVANCE_REQUESTS = 20;
const UNAVAILABLE_RETRIES = 5;

const root = fileURLToPath(new URL("../../", import.meta.url));
const world = spawn(
  process.execPath,
  [`${root}.clockgrove/scripts/dev-world.mjs`, "--port", "0", "--seed", "godot-ci"],
  { stdio: ["ignore", "pipe", "inherit"] },
);
const exited = once(world, "exit");
let failure;
let directory;
try {
  const lines = createInterface({ input: world.stdout });
  const line = await new Promise((resolve, reject) => {
    lines.once("line", resolve);
    world.once("exit", (code) => reject(new Error(`the world exited (${code}) before it was ready`)));
  });
  const ready = JSON.parse(line);
  if (ready.event !== "clockgrove.world.ready")
    throw new Error("the world's first line is not its ready line");
  const { pack, scope } = ready;
  console.log(`world ready: pack ${pack.id} ${pack.version}, space ${scope.spaceId}`);
  directory = await mkdtemp(path.join(tmpdir(), "clockgrove-live-"));
  const advancedFile = path.join(directory, "advanced.json");
  const godot = spawn(
    "bash",
    [
      `${root}scripts/godot.sh`,
      "--headless",
      "--no-header",
      "--path",
      root,
      "--script",
      "res://tests/live/journey.gd",
    ],
    {
      stdio: ["ignore", "pipe", "inherit"],
      env: {
        ...process.env,
        CLOCKGROVE_ORIGIN: ready.origin,
        CLOCKGROVE_SCOPE: JSON.stringify(ready.scope),
        CLOCKGROVE_CREDENTIAL: ready.player.credential,
        CLOCKGROVE_ADVANCED_FILE: advancedFile,
      },
    },
  );
  const godotExited = once(godot, "exit");
  let advance;
  for await (const output of createInterface({ input: godot.stdout })) {
    console.log(output);
    if (advance) continue;
    const marker = parseMarker(output);
    if (!marker) continue;
    // Settles to the failure, if any, so it is never an unhandled rejection while lines still flow.
    advance = advanceClock(ready, marker, advancedFile).then(
      () => undefined,
      (error) => {
        if (godot.exitCode === null && godot.signalCode === null) godot.kill("SIGTERM");
        return error;
      },
    );
  }
  const [code, signal] = await godotExited;
  if (!advance) throw new Error(`the Godot journey exited ${code ?? signal} before its marker`);
  const advanceFailure = await advance;
  if (advanceFailure) throw advanceFailure;
  if (code !== 0) failure = `the Godot journey exited ${code ?? signal}`;
} catch (error) {
  failure = error.message;
} finally {
  if (world.exitCode === null && world.signalCode === null) world.kill("SIGTERM");
  if (directory) await rm(directory, { recursive: true, force: true });
}
const [code, signal] = await exited;
if (code !== 0) failure ??= `the world exited ${code ?? signal} after SIGTERM, not 0`;
else console.log("world stopped: exit 0");
if (failure) {
  console.error(`live journey failed: ${failure}`);
  process.exit(1);
}
console.log("live journey passed");

/** The journey's marker line, `{"journey":"ready",...}`, or undefined for any other line. */
function parseMarker(output) {
  try {
    const value = JSON.parse(output);
    return value?.journey === "ready" ? value : undefined;
  } catch {
    return undefined;
  }
}

/** Advances the clock one simulated day past the marker and hands the revision to Godot. */
async function advanceClock(ready, marker, advancedFile) {
  const refused = await postAdvance(ready, ready.player.credential, { spanMs: 1 });
  if (refused.status !== 403)
    throw new Error(`the player's clock advance answered ${refused.status}, not 403`);
  const throughMs = Number(BigInt(marker.simulationTime) + ONE_DAY_MS);
  let answer;
  for (let request = 0; request < ADVANCE_REQUESTS && answer?.complete !== true; request++) {
    answer = await advanceOnce(ready, { throughMs });
  }
  if (answer.complete !== true)
    throw new Error(`the clock advance was still incomplete after ${ADVANCE_REQUESTS} requests`);
  if (BigInt(answer.revision) <= BigInt(marker.revision))
    throw new Error("the advance moved no revision");
  console.log(`clock advanced to revision ${answer.revision} (simulation time ${answer.simulationTime})`);
  await writeFile(`${advancedFile}.tmp`, JSON.stringify({ revision: answer.revision }));
  await rename(`${advancedFile}.tmp`, advancedFile);
}

/** One owner advance; a 503 is retried, since repeating `throughMs` is safe. */
async function advanceOnce(ready, span) {
  for (let attempt = 0; ; attempt++) {
    const response = await postAdvance(ready, ready.owner.credential, span);
    if (response.status === 200) return response.body;
    if (response.status === 503 && attempt < UNAVAILABLE_RETRIES) {
      await new Promise((resolve) => setTimeout(resolve, 1000));
      continue;
    }
    throw new Error(`the clock advance answered ${response.status} ${response.body?.error ?? ""}`);
  }
}

async function postAdvance(ready, credential, span) {
  const response = await fetch(ready.clock.advance, {
    method: "POST",
    headers: { authorization: `Bearer ${credential}`, "content-type": "application/json" },
    body: JSON.stringify({ ...ready.scope, ...span }),
  });
  const text = await response.text();
  let body;
  try {
    body = JSON.parse(text);
  } catch {
    body = undefined;
  }
  return { status: response.status, body };
}
