// [render] .add_todo
export function render(ctx, page) {  // ← the answer
  switch (ctx.status) {
    case "ok":
      page.html(`<p id="answer">Added.</p>`, {});
      return;
    case "taken":
      page.html(`<p id="answer">
        That todo is already on your list.</p>`, {});
      return;
  }
}
