// [handle] .order_mugs
pub fn handle(ctx: &HandleCtx, db: &mut WriteDb) -> Status {
    let left = ctx.prefetched.mugs.stock;
    let wanted = ctx.data.quantity;

    if left == 0 { return Status::SoldOut; }   // asks "is there any?"

    assert!(left - wanted >= 0);               // stock never goes below zero
    db.execute("UPDATE products SET stock = stock - ?1 WHERE id = 'mug'", wanted);
    Status::Ok
}
