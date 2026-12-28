// The locale a handler sees (src/locale.ts): `en-US`, on a machine of
// any. Each form that falls back to the machine's locale is run in a
// process of its own whose environment is another language's, with the
// wrappers installed and without: without, every one answers in that
// language, so that the test would see one that is not covered.
//
// Run: npx tsx packages/ts/test/locale_test.ts

import { spawnSync } from "node:child_process";
import { fileURLToPath } from "node:url";

let failed = 0;
function check(name: string, ok: boolean, detail = ""): void {
  if (ok) {
    console.log(`  ${name}: OK`);
  } else {
    failed += 1;
    console.error(`  ${name}: FAILED ${detail}`);
  }
}

/** Every form that takes the machine's locale, by what it is written
 *  as, run on values that differ between `en-US` and Turkish. */
const forms: Record<string, () => unknown> = {
  "number.toLocaleString()": () => (1234.5).toLocaleString(),
  "number.toLocaleString(undefined, options)": () =>
    (1234.5).toLocaleString(undefined, { minimumFractionDigits: 2 }),
  "number.toLocaleString([])": () => (1234.5).toLocaleString([]),
  "number.toLocaleString(\"xx\")": () => (1234.5).toLocaleString("xx"),
  "bigint.toLocaleString()": () => 1234567n.toLocaleString(),
  "array.toLocaleString()": () => [1234.5, 6].toLocaleString(),
  "Float64Array.toLocaleString()": () => new Float64Array([1234.5]).toLocaleString(),
  "date.toLocaleString()": () => new Date(0).toLocaleString(),
  "date.toLocaleDateString()": () => new Date(0).toLocaleDateString(),
  "date.toLocaleTimeString()": () => new Date(0).toLocaleTimeString(),
  "text.toLocaleUpperCase()": () => "title".toLocaleUpperCase(),
  "text.toLocaleLowerCase()": () => "TITLE".toLocaleLowerCase(),
  "text.localeCompare(text)": () => ["ı", "i", "ö", "z", "o"].sort((a, b) => a.localeCompare(b)),
  "Intl.NumberFormat()": () => Intl.NumberFormat().format(1234.5),
  "new Intl.NumberFormat()": () => new Intl.NumberFormat().format(1234.5),
  "new Intl.DateTimeFormat()": () => new Intl.DateTimeFormat().format(new Date(0)),
  "new Intl.Collator()": () => new Intl.Collator().resolvedOptions().locale,
  "new Intl.PluralRules()": () =>
    new Intl.PluralRules(undefined, { type: "ordinal" }).select(2),
  "new Intl.RelativeTimeFormat()": () => new Intl.RelativeTimeFormat().format(-1, "day"),
  "new Intl.ListFormat()": () => new Intl.ListFormat().format(["a", "b"]),
  "new Intl.Segmenter()": () => new Intl.Segmenter().resolvedOptions().locale,
  "new Intl.DisplayNames()": () =>
    new Intl.DisplayNames(undefined as any, { type: "region" }).of("DE"),
  "a class of Intl.NumberFormat": () =>
    new (class extends Intl.NumberFormat {})().format(1234.5),
  "navigator.language": () => navigator.language,
  "navigator.languages": () => navigator.languages,
};

const self = fileURLToPath(import.meta.url);
if (process.argv[2] !== undefined) {
  if (process.argv[2] === "installed") {
    (await import("../src/ambient.ts")).ambientInstall();
  }
  const answers: Record<string, unknown> = {};
  for (const [form, run] of Object.entries(forms)) answers[form] = run();
  process.stdout.write(JSON.stringify(answers));
  process.exit(0);
}

function answersOf(machine: string, how: string): Record<string, unknown> {
  const env = { ...process.env, LC_ALL: machine, LANG: machine, LANGUAGE: machine, TZ: "UTC" };
  const child = spawnSync(process.execPath, ["--import", "tsx", self, how], { env });
  if (child.status !== 0) throw new Error(`${machine} ${how}: ${child.stderr}`);
  return JSON.parse(child.stdout.toString());
}

// JavaScript gives these the machine's locale and Node 22 does not:
// held to the same answer, with none to tell apart.
const forms_same = ["text.toLocaleUpperCase()", "text.toLocaleLowerCase()"];

const american = answersOf("en_US.UTF-8", "bare");
const turkish = answersOf("tr_TR.UTF-8", "bare");
const installed = answersOf("tr_TR.UTF-8", "installed");
const plain = answersOf("C", "installed");
for (const form of Object.keys(forms)) {
  const expected = JSON.stringify(american[form]);
  if (!forms_same.includes(form)) {
    check(`${form}: another machine's, bare`, JSON.stringify(turkish[form]) !== expected, expected);
  }
  check(form, JSON.stringify(installed[form]) === expected,
    `${JSON.stringify(installed[form])}, not ${expected}`);
  check(`${form}: no language`, JSON.stringify(plain[form]) === expected,
    `${JSON.stringify(plain[form])}, not ${expected}`);
}

// A locale the code names is the code's.
{
  const { localeInstall } = await import("../src/locale.ts");
  localeInstall();
  const german = "1.234,5";
  check("a named locale", (1234.5).toLocaleString("de-DE") === german);
  check("a list of them", (1234.5).toLocaleString(["xx", "de-DE"]) === german);
  check("an Intl.Locale", (1234.5).toLocaleString(new Intl.Locale("de-DE")) === german);
  check("in an Intl constructor", new Intl.NumberFormat("de-DE").format(1234.5) === german);
  check("`instanceof` holds", new Intl.NumberFormat() instanceof Intl.NumberFormat);
  let refused = 0;
  for (const locale of ["not a locale", null]) {
    try { (1).toLocaleString(locale as any); } catch { refused += 1; }
  }
  check("what is no locale is refused", refused === 2);
}

if (failed > 0) {
  console.error(`locale_test: ${failed} failed`);
  process.exit(1);
}
console.log("locale_test: every check passed");
