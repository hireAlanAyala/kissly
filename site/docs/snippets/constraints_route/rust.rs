// [route] .add_todo
// match POST /todos
pub fn route(req: &Request) -> Option<AddTodo> {  // ← the request
    Some(AddTodo { title: req.param("title")?.to_string() })
}
