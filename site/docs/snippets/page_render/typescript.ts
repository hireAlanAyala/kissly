// [render] .add_todo
export function render(ctx, page) {
  page.html(`<li id="todo-${ctx.id}">${ctx.data.text}</li>`,
    { append: "#todos" });
  page.sig({ text: "" });
}
