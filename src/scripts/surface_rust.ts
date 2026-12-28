// The calls the Rust SDK gives a developer, for surface_check.ts, read
// by the Rust compiler: rustdoc on the pinned toolchain
// (packages/rust/rust-toolchain.toml) writes what the crate makes public
// as JSON, names, types and all, and this reads that. No crate is added:
// rustdoc is the toolchain's. Its JSON is unstable, so the flag for it
// is let through here alone (RUSTC_BOOTSTRAP), and the format's number
// is checked: a new toolchain with another one is refused until this
// file is read against it.
//
// A developer is given what `prelude` names, what the crate's root
// re-exports, and every type of the crate's those lead to: a method's
// result, a public field, a variant's fields. Each public function of
// theirs is a call, and so is a macro the prelude names. A type with no
// entry in `objects` is reported under its own name. The crate's other
// public modules hold what its tests and the build's glue use; each is
// named in `internal`, and a new one is refused until it is said to be
// one, or its types are re-exported and read.
//
// Rust has no optional argument, no default and no "any number", so an
// argument whose type holds an `Option` is read as the optional one it
// stands for.
//
// It cannot see the arguments of a macro (`params!`, `html!`), what a
// call does with what it is given, or a method from a trait: those a
// developer has by an `impl` of the standard library's (`Clone`,
// `From`), which are left out, and the crate has no trait of its own in
// what it re-exports (one is refused).

import { spawnSync } from "node:child_process";
import { readFileSync } from "node:fs";
import { join, relative } from "node:path";
import type { Argument, Call, Surface } from "./surface_check.js";

/** The format of rustdoc's JSON this was written against. */
const format_version = 57;

/** The list's name of each type a developer is given a value of. */
const objects: Record<string, string> = {
  Page: "page", PrefetchDb: "prefetch_db", WriteDb: "write_db", Execute: "write_rows",
  WorkerDb: "worker_db", Draws: "random",
};

/** The root's public modules that are not a developer's to name. */
const internal = new Set([
  "answer", "call", "context", "crc", "db", "failure", "html", "id", "items", "json", "outcome",
  "protocol_generated", "random", "route", "rows", "sha256", "value", "worker", "__kissly_glue",
]);

function snake(name: string): string {
  return name.replace(/([a-z0-9])([A-Z])/g, "$1_$2").toLowerCase();
}

/** The crate at `crate`, as rustdoc's JSON, written under `target`: its
 *  own, since cargo takes what is there for another crate of the same
 *  name for this one's. */
function rustdoc(crate: string, root: string, target: string): any {
  const pin = readFileSync(join(root, "packages/rust/rust-toolchain.toml"), "utf8");
  const channel = /^channel = "(.*)"$/m.exec(pin)?.[1];
  const version = spawnSync("rustc", ["--version"], { cwd: crate, encoding: "utf8" });
  if (channel === undefined || !version.stdout?.startsWith(`rustc ${channel} `)) {
    throw new Error(
      `the Rust SDK is read on the pinned toolchain, rustc ${channel}, and rustc here is ` +
      `${version.stdout?.trim() || "missing"}. Install it: ` +
      `(cd packages/rust && rustup toolchain install)`);
  }
  // As src/scripts/test_rust.sh: offline, locked, and with none of the
  // developer's flags.
  const env: Record<string, string | undefined> = {
    ...process.env, RUSTC_BOOTSTRAP: "1", CARGO_ENCODED_RUSTFLAGS: "", RUSTC_WRAPPER: "",
    RUSTC_WORKSPACE_WRAPPER: "", CARGO_TERM_COLOR: "never",
  };
  for (const name of [
    "RUSTFLAGS", "RUSTDOCFLAGS", "CARGO_BUILD_RUSTFLAGS", "CARGO_TARGET_DIR", "CARGO_BUILD_TARGET",
  ]) delete env[name];
  const run = spawnSync("cargo", [
    "rustdoc", "--offline", "--locked", "--lib", "--target-dir", target, "--",
    "-Z", "unstable-options", "--output-format", "json", "--document-hidden-items",
  ], { cwd: crate, encoding: "utf8", env });
  if (run.status !== 0) throw new Error(`cargo rustdoc failed:\n${run.stderr}`);
  return JSON.parse(readFileSync(join(target, "doc/kissly.json"), "utf8"));
}

class Reader {
  readonly surface: Surface = { calls: [], options: { packed: null, place: null, shown: null }, refused: [] };
  private readonly seen = new Set<number>();

  constructor(readonly doc: any, readonly crate: string, readonly root: string) {}

  private at(item: any): string {
    const file = relative(this.root, join(this.crate, item.span?.filename ?? ""));
    return `${file}:${item.span?.begin[0] ?? 0}`;
  }

  /** An item, or undefined when it is another crate's. */
  private item(id: number): any {
    const item = this.doc.index[id];
    return item?.crate_id === 0 ? item : undefined;
  }

  /** Every id a type names. */
  private typesOf(type: unknown): number[] {
    if (type === null || typeof type !== "object") return [];
    if (Array.isArray(type)) return type.flatMap((each) => this.typesOf(each));
    const path = (type as any).resolved_path;
    const own = path === undefined ? [] : [path.id as number];
    return [...own, ...Object.values(type).flatMap((each) => this.typesOf(each))];
  }

  private optional(type: unknown): boolean {
    if (type === null || typeof type !== "object") return false;
    if (Array.isArray(type)) return type.some((each) => this.optional(each));
    const path: string | undefined = (type as any).resolved_path?.path;
    if (path !== undefined && path.split("::").pop() === "Option") return true;
    return Object.values(type).some((each) => this.optional(each));
  }

  private call(object: string, item: any): void {
    const { sig, generics } = item.inner.function;
    const given: Argument[] = sig.inputs
      .filter(([name]: [string]) => name !== "self")
      .map(([name, type]: [string, unknown]) => ({
        name, loose: this.optional(type) ? "optional" : null,
      }));
    if (sig.is_c_variadic) given.push({ name: "arguments", loose: "any number" });
    // `bytes::<N>(name)`: an argument in another place.
    const consts = generics.params.filter((each: any) => each.kind.const !== undefined)
      .map((each: any) => each.name);
    const method = consts.length === 0 ? item.name : `${item.name}<${consts.join(", ")}>`;
    this.surface.calls.push({ object, method, arguments: given, at: this.at(item) });
    this.lead(sig.output);
  }

  private lead(type: unknown): void {
    for (const id of this.typesOf(type)) this.type(id);
  }

  private fields(kind: any): number[] {
    if (kind === "unit" || kind === "plain") return [];
    if (kind.tuple !== undefined) return kind.tuple.filter((id: number | null) => id !== null);
    return kind.plain?.fields ?? kind.struct?.fields ?? [];
  }

  /** The public functions of a type of the crate's, and of those it
   *  leads to. */
  type(id: number): void {
    const item = this.item(id);
    if (item === undefined || this.seen.has(id)) return;
    this.seen.add(id);
    const inner = item.inner.struct ?? item.inner.enum ?? item.inner.union;
    if (inner === undefined) {
      if (item.inner.type_alias !== undefined) return this.lead(item.inner.type_alias.type);
      this.surface.refused.push(
        `${item.name} is a ${Object.keys(item.inner)[0]} (${this.at(item)}), which ` +
        `src/scripts/surface_rust.ts does not read`);
      return;
    }
    const object = objects[item.name] ?? snake(item.name);
    if (item.inner.struct !== undefined) {
      for (const field of this.fields(inner.kind)) this.lead(this.item(field)?.inner.struct_field);
    }
    const variants = (inner.variants ?? []).map((each: number) => this.item(each));
    for (const variant of variants) {
      for (const field of this.fields(variant.inner.variant.kind)) {
        this.lead(this.item(field)?.inner.struct_field);
      }
    }
    if (object in this.surface.options) {
      this.surface.options[object] = variants.map((variant: any) => snake(variant.name));
    }
    for (const id of inner.impls) {
      const given = this.item(id)?.inner.impl;
      if (given === undefined || given.trait !== null) continue;
      for (const member of given.items.map((each: number) => this.item(each))) {
        if (member?.inner.function === undefined || member.visibility !== "public") continue;
        this.call(object, member);
      }
    }
  }

  /** What a `use` in the root or the prelude names. */
  private named(item: any): void {
    const { id, name, is_glob } = item.inner.use;
    const target = is_glob ? undefined : this.item(id);
    if (target === undefined) {
      this.surface.refused.push(
        `the re-export of ${name} (${this.at(item)}) is one src/scripts/surface_rust.ts cannot ` +
        `follow`);
    } else if (target.inner.function !== undefined) {
      this.call("functions", { ...target, name });
    } else if (target.inner.macro !== undefined) {
      this.surface.calls.push({
        object: "functions", method: `${name}!`, arguments: [], at: this.at(target),
      });
    } else if (target.inner.module !== undefined && internal.has(target.name)) {
      // `html`: the macro's name is its module's too, and a `use` takes
      // both. What the module holds is the build's.
      return;
    } else this.type(id);
  }

  crateRead(): void {
    const met = new Set<string>();
    for (const item of this.doc.index[this.doc.root].inner.module.items.map((id: number) =>
      this.item(id))) {
      if (item.inner.use !== undefined) this.named(item);
      else if (item.inner.module !== undefined && item.name === "prelude") {
        for (const id of item.inner.module.items) {
          const given = this.item(id);
          if (given.inner.use !== undefined) this.named(given);
          else {
            this.surface.refused.push(
              `prelude declares ${given.name} itself (${this.at(given)}), which nothing reads`);
          }
        }
      } else if (item.inner.module !== undefined) {
        met.add(item.name);
        if (internal.has(item.name)) continue;
        this.surface.refused.push(
          `the module ${item.name} is public (${this.at(item)}): a developer can call what is in ` +
          `it. Re-export what is theirs from the crate's root, or name it in \`internal\` ` +
          `(src/scripts/surface_rust.ts)`);
      } else if (item.inner.function !== undefined) this.call("functions", item);
      else if (item.inner.macro === undefined) this.type(item.id);
    }
    for (const name of internal) {
      if (met.has(name)) continue;
      this.surface.refused.push(`the module ${name} is gone: take it out of \`internal\``);
    }
  }
}

export function rustSurface(crate: string, root: string, target: string): Surface {
  const doc = rustdoc(crate, root, target);
  if (doc.format_version !== format_version) {
    throw new Error(
      `rustdoc wrote format ${doc.format_version}, and src/scripts/surface_rust.ts reads ` +
      `${format_version}: read the format's changes, then change the number`);
  }
  const reader = new Reader(doc, crate, root);
  reader.crateRead();
  // A type both the root and the prelude name is read once; so is a
  // macro.
  const calls = new Map(reader.surface.calls.map((call) => [`${call.at} ${call.method}`, call]));
  return { ...reader.surface, calls: [...calls.values()] };
}
