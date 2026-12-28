// The locale a handler sees: American English (`en_US`), whatever the
// machine's is (owner, 2026-12-26).
//
// `(1234.5).toLocaleString()` is "1,234.5" on one machine and "1.234,5"
// on another whose `LANG` is German: the same action would answer two
// pages, and a replay on a third machine a third. Node reads the
// machine's locale from the environment once, when it starts, and
// cannot be told another later (assigning `process.env.LC_ALL` changes
// nothing, unlike `TZ`). A project's `start` line may set its own
// environment, so the server cannot give one that holds. So every
// function that falls back to the machine's locale is wrapped here to
// be given this one: once, with the clock's and randomness's wrappers
// (`ambientInstall`, ambient.ts), for a phase, a worker and replay.
//
// A locale the code names is kept. One that this Node does not have
// falls back to American English too, where it would have fallen back
// to the machine's.

/** The locale of every machine, as JavaScript writes `en_US`. */
export const localeName = "en-US";

/** The most locales the code names whose support is remembered: more
 *  than any page formats in. Past it each is looked up at every call. */
const localesKnownMax = 64;
const localesKnown = new Map<string, boolean>();

/** `localeCompare` and the like are fast in V8 only when given one
 *  locale as text, so a locale this Node has is passed on as it is. */
function localeKnown(locale: string): boolean {
  const known = localesKnown.get(locale);
  if (known !== undefined) return known;
  // Throws a RangeError for a text that is no locale, as the call would.
  const supported = Intl.Collator.supportedLocalesOf(locale).length > 0;
  if (localesKnown.size < localesKnownMax) localesKnown.set(locale, supported);
  return supported;
}

/** The locales argument of a call, with this one where the machine's
 *  would have been taken. */
function localesGiven(locales: unknown): unknown {
  if (locales === undefined) return localeName;
  if (typeof locales === "string") return localeKnown(locales) ? locales : [locales, localeName];
  if (Array.isArray(locales)) return [...locales, localeName];
  // An `Intl.Locale`; and null, which the call refuses.
  return locales !== null && typeof locales === "object" ? [locales, localeName] : locales;
}

/** `args` with its argument `at`, the locales, made whole. */
function argsGiven(args: unknown[], at: number): unknown[] {
  const given = args.length > at ? args : [...args, ...Array(at + 1 - args.length)];
  given[at] = localesGiven(given[at]);
  return given;
}

/** A function whose argument `at` is the locales. */
function localeGuard(object: any, key: string, at: number): void {
  const original = object[key];
  if (typeof original !== "function") throw new Error(`locale: ${key} is not a function`);
  object[key] = new Proxy(original, {
    apply: (target, self, args) => Reflect.apply(target, self, argsGiven(args, at)),
  });
}

/** The constructors of `Intl` that take locales: each of them says
 *  which it has (`supportedLocalesOf`), and no other part of it does. */
function intlGuard(): number {
  let count = 0;
  for (const name of Object.getOwnPropertyNames(Intl)) {
    const original = (Intl as any)[name];
    if (typeof original !== "function" || !("supportedLocalesOf" in original)) continue;
    const wrapped = new Proxy(original, {
      apply: (target, self, args) => Reflect.apply(target, self, argsGiven(args, 0)),
      construct: (target, args, newTarget) =>
        Reflect.construct(target, argsGiven(args, 0), newTarget),
    });
    original.prototype.constructor = wrapped;
    (Intl as any)[name] = wrapped;
    count += 1;
  }
  return count;
}

/** The methods that take locales, by the prototype that has them, and
 *  the argument they are. An array's `toLocaleString` calls its items'
 *  with the locales it was given, or none: a wrapper either way. */
const methods: [object, string, number][] = [
  [Number.prototype, "toLocaleString", 0],
  [BigInt.prototype, "toLocaleString", 0],
  [Date.prototype, "toLocaleString", 0],
  [Date.prototype, "toLocaleDateString", 0],
  [Date.prototype, "toLocaleTimeString", 0],
  [String.prototype, "toLocaleLowerCase", 0],
  [String.prototype, "toLocaleUpperCase", 0],
  [String.prototype, "localeCompare", 1],
];

/** Wrap every function that falls back to the machine's locale. Once
 *  per process, before any handler module is loaded: `ambientInstall`
 *  calls it. */
export function localeInstall(): void {
  if (intlGuard() === 0) throw new Error("locale: this Node has no Intl");
  for (const [object, key, at] of methods) localeGuard(object, key, at);
  // `navigator.language` is Node's name for the machine's locale.
  const navigator = globalThis.navigator;
  if (navigator !== undefined) {
    const prototype = Object.getPrototypeOf(navigator);
    const languages = Object.freeze([localeName]);
    const property = { configurable: true, enumerable: true };
    Object.defineProperty(prototype, "language", { ...property, get: () => localeName });
    Object.defineProperty(prototype, "languages", { ...property, get: () => languages });
  }
  const found = new Intl.NumberFormat().resolvedOptions().locale;
  if (found !== localeName) throw new Error(`locale: ${found}, not ${localeName}`);
}
