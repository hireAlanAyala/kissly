db.execute("INSERT INTO todos (title, added_at) VALUES (?1, ?2)",
  [ctx.data.title, ctx.now], {});
