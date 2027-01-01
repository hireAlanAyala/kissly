#[kissly::test]
fn not_enough_mugs() {
    let ctx = HandleCtx::new()
        .prefetched(Prefetched { mugs: Mug { stock: 2 } })
        .data(Order { quantity: 3 });

    assert_eq!(order_mugs::handle(&ctx, &mut WriteDb::test()), Status::NotEnough);
}
