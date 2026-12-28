import type { PrefetchContext, PrefetchDb, RenderContext, Page } from "tigerweb-node";

// The board, drawn by every action that shows it. Its script is in this
// file too: the build knows a signal in the file that declares it.
const card = (task: any) =>
  `<li id="${task.id}" draggable="true"
    ondragstart="held = this.id">${task.name}</li>`;

const list = (tasks: any[], col: string) =>
  `<ul id="${col}" ondragover="event.preventDefault()"
    ondrop="drop(this)">
    ${tasks.filter((task) => task.col === col).map(card).join("")}
  </ul>`;

export const board = (tasks: any[]) =>
  `<div id="board">${list(tasks, "todo")}
    ${list(tasks, "doing")}${list(tasks, "done")}</div>`;

// [route] .get_board
// match GET /board
export function route() {
  return {};
}

// [prefetch] .get_board
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return {
    tasks: db.queryAll(`SELECT id, name, col FROM tasks
      ORDER BY place LIMIT 100`, []),
  };
}

// [handle] .get_board
export function handle() {
  return "ok";
}

// [render] .get_board
export function render(ctx: RenderContext, page: Page) {
  page.html(`<!DOCTYPE html>
<html>
<head><meta charset="utf-8"><title>Board</title>
<style>
#board { display: flex; gap: 1rem }
ul { flex: 1; min-height: 12rem; margin: 0; padding: 1rem; background: #eee; list-style: none }
li { margin-bottom: .5rem; padding: .5rem; background: #fff }
</style></head>
<body>
<script type="kissly">
sig held = "";
sig name = "";
sig message = "";
sig clearing = false;
async function add() {
  await action.add_task(genId(), { name });
}
async function clear() {
  clearing = true;
  try { await action.clear_done(null, {}); }
  finally { clearing = false; }
}
async function drop(list) {
  const card = document.getElementById(held);
  const from = card.parentElement;
  const next = card.nextElementSibling;
  list.append(card);
  try {
    await action.move_task(card.id, { to: list.id });
  } catch (error) {
    // The next card may have moved too.
    const place = next?.parentElement === from ? next : null;
    if (error.nothingChanged) from.insertBefore(card, place);
    else message = "No answer came. Reload to see where it is.";
  }
}
</script>
<form onsubmit="add()">
  <input required maxlength="60" aria-label="Task" value="{{name}}" oninput="name = this.value">
  <button>Add</button>
</form>
<button disabled="{{clearing}}" onclick="clear()">
  {{clearing ? "Clearing…" : "Clear done"}}
</button>
<p id="message" role="status">{{message}}</p>
${board(ctx.prefetched.tasks)}
</body>
</html>`, {});
}
