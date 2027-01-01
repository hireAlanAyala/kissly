// [route] .add_todo
// match POST /todos
export function route(req) {
  const { title } = JSON.parse(req.body);
  if (typeof title !== "string") return null;
  return { data: { title } };
}
