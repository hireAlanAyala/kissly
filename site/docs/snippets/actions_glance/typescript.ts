// [route] .add_todo
// match POST /todos
export function a(req) { /* read the request */ }

// [prefetch] .add_todo
export function b(ctx, db) { /* query the database */ }

// [handle] .add_todo
export function c(ctx, db) { /* decide and save to the database */ }

// [render] .add_todo
export function d(ctx, page) { /* build the answer */ }
