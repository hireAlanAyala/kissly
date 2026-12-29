// The install script (src/scripts/install.sh) against a server of files on
// this machine, never the network: what it installs, what it refuses, and
// that a refusal leaves everything as it was.
//
//   npx --no -- tsx src/scripts/install_test.ts [--show]
//
// (`zig build test-install`.) The script is changed in three places only:
// the version and hashes a release writes into it, the address of the
// releases, and the file that says what the processor has. The program it
// installs is a few lines of shell, and what it asks the machine (`uname`,
// `ldd`, `getconf`, `node`) are stubs in a folder that is its whole PATH.
// Played in each shell there is of `sh`, `dash`, `bash` and `busybox sh`;
// /bin/sh is dash on Debian, Ubuntu and CI, and bash elsewhere. A shell that
// runs its own tools and not the PATH's is left out, and said to be: Debian's
// and Ubuntu's busybox has its own `uname`, so no stub would reach the script.
// `--show` prints what the script said.

import { spawn, spawnSync } from "node:child_process";
import { createHash } from "node:crypto";
import {
  accessSync, chmodSync, constants, existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync,
  rmSync, symlinkSync, writeFileSync,
} from "node:fs";
import { createServer, type ServerResponse } from "node:http";
import type { AddressInfo } from "node:net";
import { tmpdir } from "node:os";
import { delimiter, join } from "node:path";
import { gzipSync } from "node:zlib";

const show = process.argv.includes("--show");
const script_text = readFileSync("src/scripts/install.sh", "utf8");
const address_public = "https://github.com/hireAlanAyala/kissly/releases";

/** What the script uses of the machine as it is. `curl` and `wget` are
 *  given by each case. */
const tools = ["sed", "grep", "gzip", "sha256sum", "mktemp", "mkdir", "rm", "mv", "chmod", "cat"];

const folder = mkdtempSync(join(tmpdir(), "install-test-"));
process.on("exit", () => rmSync(folder, { recursive: true, force: true }));

function which(name: string): string | null {
  for (const each of (process.env.PATH ?? "").split(delimiter)) {
    const path = join(each, name);
    try {
      accessSync(path, constants.X_OK);
      return path;
    } catch { /* The next one. */ }
  }
  return null;
}

function programOf(version: string): string {
  return `#!/bin/sh\n[ "$1" = --version ] || exit 9\necho "kissly ${version} (0123456789ab)"\n`;
}
const sha256 = (bytes: Buffer) => createHash("sha256").update(bytes).digest("hex");
const here = gzipSync(programOf("1.2.3"));
const earlier = gzipSync(programOf("1.2.2"));
const arm = gzipSync(programOf("1.2.3-arm"));
// Of the right hash, and no program of this machine's.
const stops = gzipSync("#!/bin/sh\necho 'no such instruction' >&2\nexit 132\n");
const not_packed = Buffer.from("not gzip at all");

/** What is served, by path, and each path that was asked for. */
type Serve = (response: ServerResponse) => void;
let served: Record<string, Buffer | Serve> = {};
let asked: string[] = [];
const server = createServer((request, response) => {
  asked.push(request.url!);
  const file = served[request.url!];
  if (file === undefined) response.writeHead(404).end("Not Found");
  else if (typeof file === "function") file(response);
  else response.writeHead(200, { "content-length": file.length }).end(file);
});
let address = "";

const file_x86 = "/releases/download/v1.2.3/kissly-x86_64-linux.gz";
const file_arm = "/releases/download/v1.2.3/kissly-aarch64-linux.gz";
const files_good = {
  [file_x86]: here,
  [file_arm]: arm,
  "/releases/download/v1.2.2/kissly-x86_64-linux.gz": earlier,
  "/releases/download/v1.2.2/SHA256SUMS": Buffer.from(
    `${sha256(arm)}  kissly-aarch64-linux.gz\n${sha256(earlier)}  kissly-x86_64-linux.gz\n`),
};

/** `text` with each edit made, its place found exactly once. */
function edited(text: string, edits: Array<[string, string]>): string {
  for (const [before, after] of edits) {
    if (text.split(before).length !== 2) throw new Error(`install.sh: ${before}: not there once`);
    text = text.replace(before, () => after);
  }
  return text;
}

type Case = {
  what: string;
  /** Stubs, by name: what each prints; null takes a tool away. */
  stubs?: Record<string, string | null>;
  /** What /proc/cpuinfo says. */
  processor?: string;
  serve?: Record<string, Buffer | Serve>;
  env?: Record<string, string>;
  /** The version of the program that is there before. */
  before?: string;
  /** Done in the case's folder before the script runs. */
  prepare?: (home: string) => void;
  /** The hash the release wrote, where it is not the file's. */
  hash?: string;
  download_with?: "curl" | "wget" | "none";
  /** On the PATH: the folder it installs into. */
  on_path?: boolean;

  exit?: number;
  /** Each is in what was said. */
  said: string[];
  not_said?: string[];
  /** The version that is there after; null: none. */
  after: string | null;
  /** Where, when not in ~/.local/bin. */
  at?: string;
  /** How many files were asked for, when it matters. */
  asked?: number;
};

const x86_new = "flags\t\t: fpu aes avx avx2 fma movbe bmi1 bmi2\n";
const machine: Record<string, string | null> = {
  "uname -s": "Linux",
  "uname -m": "x86_64",
  ldd: "ldd (Ubuntu GLIBC 2.35-0ubuntu3) 2.35",
  getconf: "64",
  node: "v22.11.0",
};
const nothing = "= saved: nothing was changed";
const cut: Serve = (response) => {
  response.writeHead(200, { "content-length": here.length });
  response.write(here.subarray(0, here.length / 2), () => response.destroy());
};

const cases: Case[] = [
  {
    what: "a first install says what is there, what to type and where to begin",
    said: [
      "Downloading Kissly 1.2.3", "Installed kissly 1.2.3 (0123456789ab) as $HOME/.local/bin/kissly",
      "does not look in $HOME/.local/bin yet",
      `echo 'export PATH="$HOME/.local/bin:$PATH"' >> ~/.bashrc`, "Begin: kissly new --ts myapp",
    ],
    not_said: ["Node.js", "Updated", "error"],
    after: "1.2.3",
    asked: 1,
  },
  { what: "with wget", download_with: "wget", said: ["Installed kissly 1.2.3"], after: "1.2.3" },
  {
    what: "on ARM, the other file",
    stubs: { "uname -m": "aarch64" },
    processor: "Features\t: fp asimd aes pmull\n",
    said: ["Installed kissly 1.2.3-arm"],
    after: "1.2.3-arm",
  },
  {
    what: "its folder on the PATH: nothing about it",
    on_path: true,
    said: ["Installed"],
    not_said: ["PATH", "starts another"],
    after: "1.2.3",
  },
  {
    what: "another kissly is found first",
    on_path: true,
    stubs: { kissly: "kissly 0.9.0 (0123456789ab)" },
    said: ["Typing `kissly` starts another one, $TOOLS/kissly"],
    after: "1.2.3",
  },
  {
    what: "zsh", env: { SHELL: "/usr/bin/zsh" }, said: [">> ~/.zshrc"], not_said: [".bashrc"],
    after: "1.2.3",
  },
  {
    what: "fish", env: { SHELL: "/usr/bin/fish" },
    said: ["    fish_add_path $HOME/.local/bin"], not_said: ["export PATH", "And once"],
    after: "1.2.3",
  },
  { what: "no known shell", env: { SHELL: "" }, said: [">> ~/.profile"], after: "1.2.3" },
  {
    what: "again, over an older one: from which version to which",
    before: "1.2.2",
    said: ["it was kissly 1.2.2 (0123456789ab), and is kissly 1.2.3 (0123456789ab)"],
    not_said: ["Installed"],
    after: "1.2.3",
  },
  { what: "again, the same", before: "1.2.3", said: ["was there already"], after: "1.2.3" },
  {
    what: "over one that does not run",
    prepare: (home) => {
      mkdirSync(join(home, ".local/bin"), { recursive: true });
      writeFileSync(join(home, ".local/bin/kissly"), "#!/bin/sh\nexit 1\n", { mode: 0o755 });
    },
    said: ["it was one that did not run, and is kissly 1.2.3"],
    after: "1.2.3",
  },
  {
    what: "another version, by the hashes of its own release",
    env: { KISSLY_VERSION: "1.2.2" },
    said: ["Downloading Kissly 1.2.2", "Installed kissly 1.2.2"],
    after: "1.2.2",
    asked: 2,
  },
  {
    what: "another version, whose hash is another",
    env: { KISSLY_VERSION: "1.2.2" },
    serve: { ...files_good, "/releases/download/v1.2.2/kissly-x86_64-linux.gz": here },
    exit: 1, said: ["error[download_other]", nothing], after: null,
  },
  {
    what: "another version, and its hashes do not name the file",
    env: { KISSLY_VERSION: "1.2.2" },
    serve: { ...files_good, "/releases/download/v1.2.2/SHA256SUMS": Buffer.from("no hashes\n") },
    exit: 1, said: ["error[download_other]", nothing], after: null,
  },
  {
    what: "a version there is not",
    env: { KISSLY_VERSION: "9.9.9" },
    before: "1.2.2",
    exit: 1,
    said: ["error[download_failed]", "v9.9.9/SHA256SUMS", nothing, "The versions there are:"],
    after: "1.2.2",
  },
  {
    what: "a folder of the person's choosing",
    env: { KISSLY_DIR: "$HOME/my tools" },
    said: ["as $HOME/my tools/kissly"], after: "1.2.3", at: "my tools",
  },
  {
    what: "a folder named from where one is, with a slash at its end",
    env: { KISSLY_DIR: "tools/" },
    said: ["as $HOME/tools/kissly"], after: "1.2.3", at: "tools",
  },
  {
    what: "no HOME, and no folder",
    env: { HOME: "" }, exit: 1, said: ["error[folder_closed]: HOME is not set"], after: null, asked: 0,
  },

  {
    what: "the wrong hash: the older one stays",
    before: "1.2.2", hash: sha256(earlier), exit: 1,
    said: ["error[download_other]", sha256(here), sha256(earlier), nothing], after: "1.2.2",
  },
  {
    what: "a download cut half way",
    before: "1.2.2", serve: { [file_x86]: cut }, exit: 1,
    said: ["error[download_failed]", nothing], after: "1.2.2",
  },
  {
    what: "a download cut half way, with wget",
    // GNU's asks again, ten times, from where it was.
    download_with: "wget", stubs: { wget: "cut" }, before: "1.2.2", exit: 1,
    said: ["error[download_other]", nothing], after: "1.2.2",
  },
  {
    what: "404",
    serve: {}, exit: 1, said: ["error[download_failed]", nothing], after: null,
  },
  {
    what: "404, with wget",
    download_with: "wget", serve: {}, exit: 1, said: ["error[download_failed]", nothing], after: null,
  },
  {
    what: "the right hash of what is not packed",
    hash: sha256(not_packed), serve: { [file_x86]: not_packed }, before: "1.2.2", exit: 1,
    said: ["error[disk_full]", nothing], after: "1.2.2",
  },
  {
    what: "a program that does not run here: the older one stays",
    hash: sha256(stops), serve: { [file_x86]: stops }, before: "1.2.2", exit: 1,
    said: ["no such instruction", "error[program_stopped]", nothing], after: "1.2.2",
  },
  {
    what: "a folder one cannot write in",
    prepare: (home) => {
      mkdirSync(join(home, ".local/bin"), { recursive: true });
      chmodSync(join(home, ".local/bin"), 0o555);
    },
    exit: 1, said: ["error[folder_closed]: you cannot write in $HOME/.local/bin", nothing],
    after: null, asked: 0,
  },
  {
    what: "a folder in the program's place",
    prepare: (home) => mkdirSync(join(home, ".local/bin/kissly"), { recursive: true }),
    exit: 1, said: ["error[folder_closed]: $HOME/.local/bin/kissly is a folder"],
    after: null, asked: 0,
  },
  {
    what: "no curl and no wget",
    download_with: "none", exit: 1, said: ["error[tool_missing]: there is no `curl` and no `wget`"],
    after: null, asked: 0,
  },
  {
    what: "no gzip", stubs: { gzip: null },
    exit: 1, said: ["error[tool_missing]: there is no `gzip`"], after: null, asked: 0,
  },
  {
    what: "no sha256sum", stubs: { sha256sum: null },
    exit: 1, said: ["error[tool_missing]: there is no `sha256sum`"], after: null, asked: 0,
  },

  {
    what: "a Mac", stubs: { "uname -s": "Darwin", "uname -m": "arm64" },
    exit: 1, said: ["error[system_other]", "this is a Mac", "virtual machine"], after: null, asked: 0,
  },
  {
    what: "Windows", stubs: { "uname -s": "MINGW64_NT-10.0-22631" },
    exit: 1, said: ["error[system_other]", "this is Windows", "WSL 2"], after: null, asked: 0,
  },
  {
    what: "another system", stubs: { "uname -s": "FreeBSD" },
    exit: 1, said: ["error[system_other]", "this is FreeBSD"], after: null, asked: 0,
  },
  {
    what: "another processor", stubs: { "uname -m": "riscv64" },
    exit: 1, said: ["error[processor_other]", "riscv64"], after: null, asked: 0,
  },
  {
    what: "a 32-bit system on a 64-bit kernel", stubs: { "uname -m": "aarch64", getconf: "32" },
    exit: 1, said: ["error[processor_other]: this Linux is a 32-bit one"], after: null, asked: 0,
  },
  {
    what: "a PC too old", processor: "flags\t\t: fpu aes avx sse4_2\n",
    exit: 1, said: ["error[processor_old]", "avx2"], after: null, asked: 0,
  },
  {
    what: "a Raspberry Pi 4", stubs: { "uname -m": "aarch64" },
    processor: "Features\t: fp asimd evtstrm crc32 cpuid\n",
    exit: 1, said: ["error[processor_old]", "aes", "Raspberry Pi 5"], after: null, asked: 0,
  },
  {
    what: "Alpine", stubs: { ldd: "musl libc (x86_64)" },
    exit: 1, said: ["error[libc_other]", "musl", "Ubuntu, Debian or Fedora"], after: null, asked: 0,
  },
  {
    what: "too old a glibc", stubs: { ldd: "ldd (GNU libc) 2.17" },
    exit: 1, said: ["error[libc_old]", "glibc 2.17", "2.28"], after: null, asked: 0,
  },
  { what: "the oldest glibc", stubs: { ldd: "ldd (GNU libc) 2.28" }, said: ["Inst"], after: "1.2.3" },
  { what: "no ldd to ask", stubs: { ldd: null }, said: ["Installed"], after: "1.2.3" },

  {
    what: "no Node", stubs: { node: null },
    said: ["needs Node.js 22 or later, and there is none on your PATH", "#nodejs", "Begin:"],
    after: "1.2.3",
  },
  {
    what: "an old Node", stubs: { node: "v18.19.1" },
    said: ["needs Node.js 22 or later, and this one is v18.19.1", "#nodejs"], after: "1.2.3",
  },
];

let failed = 0;
let passed = 0;

/** What `text` with the names of folders in it is, in a case. */
function named(text: string, home: string, tools_path: string): string {
  return text.replaceAll("$HOME", home).replaceAll("$TOOLS", tools_path);
}

type Run = { code: number | null; said: string };
function run(shell: string[], script: string, env: Record<string, string>, cwd: string) {
  return new Promise<Run>((resolve) => {
    // From standard input, as `curl ... | sh` gives it.
    const child = spawn(shell[0], shell.slice(1), { env, cwd, stdio: ["pipe", "pipe", "pipe"] });
    let said = "";
    child.stdout.on("data", (bytes) => said += bytes);
    child.stderr.on("data", (bytes) => said += bytes);
    // A shell that stopped early reads no more.
    child.stdin.on("error", () => {});
    child.stdin.end(script);
    const timer = setTimeout(() => child.kill("SIGKILL"), 30_000);
    child.on("close", (code) => {
      clearTimeout(timer);
      resolve({ code, said });
    });
  });
}

/** The PATH of a case: the tools of this machine, and the stubs. */
function toolsMake(path: string, each: Case): void {
  mkdirSync(path);
  const stubs = { ...machine, ...each.stubs };
  const stub = (name: string, text: string) =>
    writeFileSync(join(path, name), `#!/bin/sh\n${text}\n`, { mode: 0o755 });
  const download_with = each.download_with ?? "curl";
  const real = download_with === "none" ? tools : [...tools, download_with];
  for (const name of real) {
    if (stubs[name] === undefined) symlinkSync(which(name)!, join(path, name));
  }
  stub("uname", `[ "$1" = -s ] && echo '${stubs["uname -s"]}' || echo '${stubs["uname -m"]}'`);
  for (const name of ["ldd", "getconf", "node", "kissly"]) {
    if (typeof stubs[name] === "string") stub(name, `echo '${stubs[name]}'`);
  }
  // A wget that gave half of it and says that all is well.
  if (stubs.wget === "cut") stub("wget", `echo half >"$2"`);
}

let count = 0;
async function play(shell: string[], each: Case): Promise<void> {
  count += 1;
  const at = join(folder, String(count));
  const home = join(at, "home");
  const tools_path = join(at, "tools");
  mkdirSync(home, { recursive: true });
  toolsMake(tools_path, each);
  writeFileSync(join(at, "cpuinfo"), each.processor ?? x86_new);
  const installed = join(home, ".local/bin");
  if (each.before) {
    mkdirSync(installed, { recursive: true });
    writeFileSync(join(installed, "kissly"), programOf(each.before), { mode: 0o755 });
  }
  each.prepare?.(home);
  const script = edited(script_text, [
    ["@VERSION@", "1.2.3"],
    ["@SHA256_X86_64@", each.hash ?? sha256(here)],
    ["@SHA256_AARCH64@", sha256(arm)],
    [`releases=${address_public}\n`, `releases=${address}\n`],
    ["--proto '=https'", "--proto '=http'"],
    ["[ -r /proc/cpuinfo ]", `[ -r '${join(at, "cpuinfo")}' ]`],
    ['"$feature" /proc/cpuinfo ', `"$feature" '${join(at, "cpuinfo")}' `],
  ]);
  served = each.serve ?? files_good;
  asked = [];
  const env: Record<string, string> = { HOME: home, SHELL: "/bin/bash", PATH: tools_path };
  if (each.on_path) env.PATH += `:${installed}`;
  for (const [name, value] of Object.entries(each.env ?? {})) {
    env[name] = named(value, home, tools_path);
  }

  const { code, said } = await run(shell, script, env, home);
  const wrong: string[] = [];
  if (code !== (each.exit ?? 0)) wrong.push(`exit ${code}, not ${each.exit ?? 0}`);
  for (const text of each.said) {
    if (!said.includes(named(text, home, tools_path))) wrong.push(`not said: ${text}`);
  }
  for (const text of each.not_said ?? []) if (said.includes(text)) wrong.push(`said: ${text}`);
  if (each.asked !== undefined && asked.length !== each.asked) {
    wrong.push(`${asked.length} files asked for, not ${each.asked}: ${asked}`);
  }
  const place = join(home, each.at ?? ".local/bin");
  const program = join(place, "kissly");
  const after = existsSync(program)
    ? spawnSync(program, ["--version"], { encoding: "utf8" }).stdout?.split(" ")[1] ?? null
    : null;
  if (after !== each.after) wrong.push(`there after it: ${after}, not ${each.after}`);
  // Nothing half there, and no file of the person's written.
  const left = existsSync(place) ? readdirSync(place).filter((name) => name !== "kissly") : [];
  if (left.length > 0) wrong.push(`left behind: ${left}`);
  for (const name of readdirSync(home)) {
    if (![".local", each.at].includes(name)) wrong.push(`written: ~/${name}`);
  }
  if (existsSync(installed)) chmodSync(installed, 0o755);

  if (wrong.length === 0) passed += 1;
  else failed += 1;
  if (wrong.length === 0 && !show) return;
  const print = wrong.length === 0 ? console.log : console.error;
  print(`${wrong.length === 0 ? "as expected" : "FAILED"}: ${shell.join(" ")}: ${each.what}`);
  for (const text of wrong) print(`      ${text}`);
  for (const line of said.trimEnd().split("\n")) print(`        ${line}`);
}

/** The script cut at any place does nothing. Cut where its code begins,
 *  within it at every 97th byte and at each line's end, and before its
 *  last brace. */
async function playCut(shell: string[]): Promise<void> {
  const at = join(folder, `cut-${shell[0].replaceAll("/", "-")}`);
  const home = join(at, "home");
  const tools_path = join(at, "tools");
  mkdirSync(home, { recursive: true });
  toolsMake(tools_path, cases[0]);
  const script = edited(script_text, [
    [`releases=${address_public}\n`, `releases=${address}\n`],
    ["--proto '=https'", "--proto '=http'"],
  ]);
  const start = script.indexOf("\n{") + 2;
  const end = script.lastIndexOf("}");
  const places = new Set<number>([start, end]);
  for (let index = start; index < end; index += 1) {
    if (script[index] === "\n" || index % 97 === 0) places.add(index);
  }
  served = files_good;
  asked = [];
  let wrong: string | null = null;
  for (const place of places) {
    const env = { HOME: home, PATH: tools_path };
    const { code, said } = await run(shell, script.slice(0, place), env, home);
    if (code === 0 || asked.length > 0 || readdirSync(home).length > 0 ||
      said.includes("Kissly")) {
      wrong = `cut at byte ${place}: exit ${code}, ${asked.length} files asked for\n${said}`;
      break;
    }
  }
  if (wrong === null) passed += 1;
  else failed += 1;
  if (wrong !== null) console.error(`FAILED: ${shell.join(" ")}: ${wrong}`);
}

/** Whether `shell` runs the `uname` of the PATH, and not one it has itself. */
function stubsReach(shell: string[]): boolean {
  const tools_path = join(folder, "stubs-reach");
  mkdirSync(tools_path, { recursive: true });
  writeFileSync(join(tools_path, "uname"), "#!/bin/sh\necho stub\n", { mode: 0o755 });
  const said = spawnSync(shell[0], [...shell.slice(1), "-c", "uname -s"], {
    // A HOME of its own and no stdin: bash reads ~/.bashrc when its stdin is
    // a socket, as a child's is, and that file may set the PATH.
    encoding: "utf8", env: { PATH: tools_path, HOME: tools_path }, stdio: ["ignore", "pipe", "pipe"],
  });
  return said.stdout.trim() === "stub";
}

async function main(): Promise<void> {
  if (process.getuid?.() === 0) throw new Error("not as root: a closed folder is open to it");
  await new Promise<void>((resolve) => server.listen(0, "127.0.0.1", resolve));
  address = `http://127.0.0.1:${(server.address() as AddressInfo).port}/releases`;

  const shells: string[][] = [];
  for (const name of ["sh", "dash", "bash", "busybox"]) {
    const path = which(name);
    if (path === null) continue;
    const shell = name === "busybox" ? [path, "sh"] : [path];
    if (stubsReach(shell)) shells.push(shell);
    else if (name === "busybox") console.log(`left out: ${path}, which runs its own tools`);
    else throw new Error(`${path} does not run the PATH's tools`);
  }
  if (shells.length === 0) throw new Error("no shell to play the script in");
  for (const shell of shells) {
    for (const each of cases) await play(shell, each);
    await playCut(shell);
  }
  server.close();
  const names = shells.map((shell) => shell.join(" ")).join(", ");
  console.log(`install.sh: ${passed} as expected, ${failed} not, in ${names}`);
  process.exitCode = failed === 0 ? 0 : 1;
}

void main();
