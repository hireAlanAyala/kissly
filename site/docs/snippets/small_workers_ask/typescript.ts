// [handle] .create_order
db.execute(`INSERT INTO orders (id, total, payment)
  VALUES (?1, ?2, 'charging')`, [ctx.id, total], { rows: 1 });
worker.charge_payment(ctx.id, { amount: total, key: ctx.id });
return "ok";
