// [route] .add_todo
// match POST /todos
fn a(req) { /* read the request */ }

// [prefetch] .add_todo
fn b(ctx, db) { /* query the database */ }

// [handle] .add_todo
fn c(ctx, db) { /* decide and save to the database */ }

// [render] .add_todo
fn d(ctx) { /* build the answer */ }
