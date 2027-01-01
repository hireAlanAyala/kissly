// [worker] .charge_payment
// timeout 30s
// failed .payment_unknown
export async function charge_payment(ctx) {
  const answer = await bank.charge(ctx.data.amount, { key: ctx.data.key });
  action.payment_answered(ctx.id, answer);
}
