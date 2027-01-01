// What every call of the SDK is given: the same arguments each time,
// none optional and none with a default, its options or its list last
// and always there, empty when there is nothing to say
// (docs/internal/decision-one-call-shape.md; the calls themselves are
// packages/vectors/surface.json).
//
// The build refuses a call that leaves its last argument out, at the
// developer's line, wherever it can read the call
// (src/annotation_call_shape.zig). These are for the calls it cannot:
// the call throws, and says what to write.

/** Every call these check takes two arguments: what it is about, and
 *  its options or its list. */
const arguments_count = 2;

/** Why a call given `given` arguments, the last of them `last`, is
 *  refused, or null. `write` is the call as it is written with nothing
 *  to say. `undefined` is an argument left out, however it came there. */
export function argumentsRefusal(write: string, given: number, last: unknown): string | null {
  if (given > arguments_count) {
    return `given ${given} arguments; it takes ${arguments_count}`;
  }
  if (last === undefined) {
    return `its last argument is left out; it is always given, empty when there is nothing ` +
      `to say: ${write}`;
  }
  return null;
}

/** Throw unless the call `what` was given what it takes. */
export function argumentsCheck(what: string, write: string, given: number, last: unknown): void {
  const refusal = argumentsRefusal(write, given, last);
  if (refusal !== null) throw new Error(`${what}: ${refusal}`);
}

/** Why the parameters of a statement, given as `name(sql, parameters)`,
 *  are refused, or null when they are one list. A value on its own is
 *  the call as it was written before, and read as a list it would be
 *  another statement. The caller copies the list (`slice`): one array
 *  filled again for each write of a loop is sent as it was at each
 *  call. */
export function parametersRefusal(
  name: string, given: number, parameters: unknown,
): string | null {
  if (given === arguments_count && Array.isArray(parameters)) return null;
  const refused = argumentsRefusal(`${name}(sql, [])`, given, parameters) ??
    `its parameters are ${described(parameters)}`;
  return `${name}(sql, parameters): ${refused}. The parameters are one list, ?1 its first ` +
    `value: ${name}(sql, [value]), or ${name}(sql, []) with none`;
}

/** Why a write, given as `name(sql, parameters, options)`, is refused
 *  for its shape, or null: three arguments, the parameters one list.
 *  What the options hold is `writeOptionsRefusal`'s (answer.ts). A call
 *  with two arguments is the write as it was before its rows were an
 *  option, so the refusal shows both lines. */
export function writeRefusal(name: string, given: number, parameters: unknown): string | null {
  const write = `${name}(sql, [value], {}), or ${name}(sql, [value], { rows: 1 }) for a write ` +
    "that says its rows (in place of `.expectRows(1)`)";
  if (given !== write_arguments_count) {
    return `${name}(sql, parameters, options): given ${given} arguments; it takes ` +
      `${write_arguments_count}, the options always given: ${write}`;
  }
  if (!Array.isArray(parameters)) {
    return `${name}(sql, parameters, options): its parameters are ${described(parameters)}. ` +
      `The parameters are one list, ?1 its first value: ${write}`;
  }
  return null;
}

/** A write takes three: its SQL, its parameters and its options. */
const write_arguments_count = 3;

function described(value: unknown): string {
  if (value === null) return "null";
  if (value instanceof Uint8Array) return "bytes";
  return typeof value === "object" ? "an object" : `a ${typeof value}`;
}
