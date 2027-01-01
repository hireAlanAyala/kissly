test("not enough mugs", () => {
  const ctx = { prefetched: { mugs: { stock: 2 } }, data: { quantity: 3 } };
  const saved = [];
  const db = { execute: (...write) => saved.push(write) };

  assert.equal(handle(ctx, db), "not_enough");
  assert.equal(saved.length, 0);
});
