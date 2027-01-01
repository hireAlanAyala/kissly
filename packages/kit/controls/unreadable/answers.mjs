// A control of the kit's: TypeScript's adapter, with one thing changed on
// the way out. An answer that says "the CALL could not be read" is made to
// say "an action threw" (`threw`), or to say the CALL was answered
// (`good`). The kit must find the rule `malformed` NOT MET on each.
//
// Run as: node answers.mjs threw|good <the replay command and its arguments>

import { spawn } from "node:child_process";
import { writeSync } from "node:fs";

const tag_result = 0x11;
const flag_success = 0;
const flag_failure = 1;
const class_threw = 1;
const class_unreadable = 4;

const out = Number(process.env.FRAMEWORK_REPLAY_FD);
const good = process.argv[2] === "good";
const child = spawn(process.argv[3], process.argv.slice(4), {
  stdio: ["inherit", "inherit", "inherit", "pipe"],
  env: { ...process.env, FRAMEWORK_REPLAY_FD: "3" },
});

// Each answer: [length: u32 LE][tag][request id: 8][flag][data], and a
// failure's data begins with its class.
let held = Buffer.alloc(0);
child.stdio[3].on("data", (chunk) => {
  held = Buffer.concat([held, chunk]);
  while (held.length >= 4 && held.length >= 4 + held.readUInt32LE(0)) {
    const size = 4 + held.readUInt32LE(0);
    const frame = Buffer.from(held.subarray(0, size));
    if (frame[4] === tag_result && frame[13] === flag_failure && frame[14] === class_unreadable) {
      if (good) frame[13] = flag_success;
      else frame[14] = class_threw;
    }
    writeSync(out, frame);
    held = held.subarray(size);
  }
});
child.on("exit", (code) => {
  process.exitCode = code ?? 1;
});
