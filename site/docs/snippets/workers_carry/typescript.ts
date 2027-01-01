// [worker] .send_share_email
// timeout 30s
// failed .share_failed
export async function send_share_email(ctx) {
  const receipt = await email.send(ctx.data.to);
  action.share_sent(ctx.id, { receipt: receipt.id });
}
