// The live journey: starts the pinned engine's local world, connects the add-on to it headless
// with the player credential (tests/live/journey.gd), round-trips a Say, then stops the world with
// SIGTERM and checks that it exits 0. Needs `bash scripts/clockgrove.sh fetch` and the engine's
// PostgreSQL toolchain (`bash scripts/clockgrove.sh toolchain postgresql pgvector`).
//   node tests/live/run.mjs
// The world's ready line carries credentials: it is parsed, never printed.
import { spawn } from "node:child_process";
import { once } from "node:events";
import { createInterface } from "node:readline";
import { fileURLToPath } from "node:url";

const root = fileURLToPath(new URL("../../", import.meta.url));
const world = spawn(
  process.execPath,
  [`${root}.clockgrove/scripts/dev-world.mjs`, "--port", "0", "--seed", "godot-ci"],
  { stdio: ["ignore", "pipe", "inherit"] },
);
const exited = once(world, "exit");
let failure;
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
      stdio: "inherit",
      env: {
        ...process.env,
        CLOCKGROVE_ORIGIN: ready.origin,
        CLOCKGROVE_SCOPE: JSON.stringify(ready.scope),
        CLOCKGROVE_CREDENTIAL: ready.player.credential,
      },
    },
  );
  const [code] = await once(godot, "exit");
  if (code !== 0) failure = `the Godot journey exited ${code}`;
} catch (error) {
  failure = error.message;
} finally {
  if (world.exitCode === null && world.signalCode === null) world.kill("SIGTERM");
}
const [code, signal] = await exited;
if (code !== 0) failure ??= `the world exited ${code ?? signal} after SIGTERM, not 0`;
else console.log("world stopped: exit 0");
if (failure) {
  console.error(`live journey failed: ${failure}`);
  process.exit(1);
}
console.log("live journey passed");
