// [handle] .order_mugs
export function handle(ctx, db) {
  const left = ctx.prefetched.mugs.stock;
  const wanted = ctx.data.quantity;

  if (left === 0) return "sold_out";   // asks "is there any?"

  assert(left - wanted >= 0);          // stock never goes below zero
  db.execute("UPDATE products SET stock = stock - ?1 WHERE id = 'mug'",
    [wanted], { rows: 1 });
  return "ok";
}
