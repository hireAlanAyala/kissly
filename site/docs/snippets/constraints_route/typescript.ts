// [route] .add_todo
// match POST /todos
export function route(req) {  // ← the request
  const { title } = JSON.parse(req.body);
  if (typeof title !== "string") return null;
  return { data: { title } };
}
