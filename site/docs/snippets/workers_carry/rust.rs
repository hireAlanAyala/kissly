// [worker] .send_share_email
// timeout 30s
// failed .share_failed
pub async fn send_share_email(ctx: WorkerCtx<ShareEmail>) -> Result<()> {
    let receipt = email::send(&ctx.data.to).await?;
    action::share_sent(ctx.id, Sent { receipt: receipt.id })
}
