//! Signing in with a code that was sent: read by who is asking and by
//! the time.

use kissly::prelude::*;

/// How long a code is good for, in milliseconds.
const CODE_LIFE_MS: i64 = 10 * 60 * 1000;
/// The digits of a code: a longer one is no request.
const CODE_MAX: usize = 6;

pub struct Sent {
    code: String,
}

struct AccountRow {
    #[allow(dead_code)]
    email: String,
}

struct CodeRow {
    user_id: Id,
    #[allow(dead_code)]
    sent_at: i64,
}

pub struct Prefetched {
    account: Option<AccountRow>,
    code: Option<CodeRow>,
}

pub enum Status {
    Ok,
    CodeUnknown,
    SignedInAlready,
}

// [route] .sign_in
// match POST /sign-in
pub fn route(req: &Request) -> Option<Sent> {
    let body = req.json()?;
    let code = body.text("code")?;
    if code.len() > CODE_MAX {
        return None;
    }
    Some(Sent { code: code.to_owned() })
}

// [prefetch] .sign_in
pub fn prefetch(ctx: &PrefetchCtx<Sent>, db: &mut PrefetchDb) -> Prefetched {
    Prefetched {
        account: db.query("SELECT email FROM users WHERE id = ?1", params![ctx.user]),
        code: db.query(
            "SELECT user_id, sent_at FROM codes WHERE code = ?1 AND sent_at > ?2",
            params![ctx.data.code, ctx.now - CODE_LIFE_MS],
        ),
    }
}

// [handle] .sign_in
pub fn handle(ctx: &HandleCtx<Sent, Prefetched>, db: &mut WriteDb) -> Outcome<Status> {
    if ctx.prefetched.account.is_some() {
        return Outcome::new(Status::SignedInAlready);
    }
    let Some(code) = &ctx.prefetched.code else {
        return Outcome::new(Status::CodeUnknown);
    };
    db.execute(
        "INSERT INTO sign_ins (user_id, at_us) VALUES (?1, ?2)",
        params![code.user_id, ctx.now_us],
        Written::default(),
    );
    Outcome::new(Status::Ok).sign_in(code.user_id)
}

// [render] .sign_in
pub fn render(ctx: &RenderCtx<Sent, Prefetched, Status>, page: &mut Page) {
    match ctx.status {
        Status::Ok => page.run("location.assign(to)", &[("to", "/".into())]),
        Status::CodeUnknown => page.sig(&[("message", "That code is not one we sent.".into())]),
        Status::SignedInAlready => page.sig(&[("message", "You are signed in.".into())]),
    }
}
