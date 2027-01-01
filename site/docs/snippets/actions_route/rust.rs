// [route] .add_todo
// match POST /todos
pub fn route(req: &Request) -> Option<AddTodo> {
    Some(AddTodo { title: req.param("title")?.to_string() })
}
