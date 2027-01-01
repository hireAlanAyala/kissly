// [render] .add_todo
pub fn render(ctx: &RenderCtx) -> Answer {
    vec![
        html(format!(
            "<li id='todo-{}'>{}</li>",
            ctx.id,
            esc(&ctx.body.text),
        )),
        signals(sig! { text: "" }),
    ]
}
