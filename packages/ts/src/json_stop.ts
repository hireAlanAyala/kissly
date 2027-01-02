// Where a text stops being JSON, in numbers: for a failure's words about
// data a person sent. The engine's own words (`JSON.parse`) quote the
// text around the fault, and a failure's words go to the server's log
// and into the failure record, where a visitor's data has no place
// (docs/internal/decision-failure-record.md, "What the log prints").

// One token of JSON, with the space before it (RFC 8259): a mark, a
// whole string, or another whole value. One character of a string at a
// time, so that no text is tried twice.
const token =
  /[ \t\n\r]*(?:([{}[\],:])|("(?:[^"\\\x00-\x1f]|\\(?:["\\/bfnrt]|u[0-9a-fA-F]{4}))*")|(-?(?:0|[1-9][0-9]*)(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?|true|false|null))/y;
const space = /[ \t\n\r]*/y;

/** What may come next. `first` and `first_key`: the opening mark was just
 *  read, so the closing one may follow. */
type Next = "value" | "first" | "key" | "first_key" | "colon" | "after";

/** The byte of `text` its first token that is not JSON's begins at, in
 *  words with the size: "at byte 9 of 40"; or that it ended too early. A
 *  string that does not end is said at its opening quote. Null when the
 *  text is JSON. */
export function jsonStop(text: string): string | null {
  const size = Buffer.byteLength(text, "utf8");
  const at = jsonStopIndex(text);
  if (at === null) return null;
  if (at === text.length) return `it ends too early, at byte ${size}`;
  return `at byte ${Buffer.byteLength(text.slice(0, at), "utf8")} of ${size}`;
}

function jsonStopIndex(text: string): number | null {
  const open: Array<"{" | "["> = [];
  let next: Next = "value";
  let pos = 0;
  // Each turn reads a token of one character or more, or returns.
  while (true) {
    space.lastIndex = pos;
    const start = pos + space.exec(text)![0].length;
    if (next === "after" && open.length === 0) return start === text.length ? null : start;
    token.lastIndex = pos;
    const read = token.exec(text);
    if (read === null) return start;
    const [, mark, string] = read;
    const inside = open[open.length - 1];
    if (mark === "}" || mark === "]") {
      const empty = mark === "}" ? "first_key" : "first";
      if (inside !== (mark === "}" ? "{" : "[")) return start;
      if (next !== "after" && next !== empty) return start;
      open.pop();
      next = "after";
    } else if (next === "after") {
      if (mark !== ",") return start;
      next = inside === "{" ? "key" : "value";
    } else if (next === "colon") {
      if (mark !== ":") return start;
      next = "value";
    } else if (next === "key" || next === "first_key") {
      if (string === undefined) return start;
      next = "colon";
    } else if (mark === "{" || mark === "[") {
      open.push(mark);
      next = mark === "{" ? "first_key" : "first";
    } else {
      if (mark !== undefined) return start;
      next = "after";
    }
    pos = token.lastIndex;
  }
}
