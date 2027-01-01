// [render] .add_todo
pub fn render(ctx: &RenderCtx) -> String {
    match ctx.status {
        Status::Ok => "<p>Added.</p>".into(),
        Status::Taken => "<p>That todo is already on your list.</p>".into(),
    }
}
