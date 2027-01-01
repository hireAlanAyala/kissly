//! The visitor's notes: a new one, refused when there are too many.

use kissly::prelude::*;

/// The most notes a visitor keeps.
const NOTES_MAX: usize = 3;
/// The longest name, in bytes: a longer one is no request.
const NAME_MAX: usize = 100;

pub struct NewNote {
    name: String,
    pinned: bool,
}

struct NoteRow {
    #[allow(dead_code)]
    id: Id,
    #[allow(dead_code)]
    name: String,
}

pub struct Prefetched {
    notes: Vec<NoteRow>,
}

pub enum Status {
    Ok,
    NameMissing,
    TooMany,
}

// [route] .add_note
// match POST /notes
// query pinned
pub fn route(req: &Request) -> Option<NewNote> {
    let body = req.json()?;
    let name = body.text("name")?;
    if name.len() > NAME_MAX {
        return None;
    }
    Some(NewNote { name: name.to_owned(), pinned: req.param("pinned").is_some() })
}

// [prefetch] .add_note
pub fn prefetch(ctx: &PrefetchCtx<NewNote>, db: &mut PrefetchDb) -> Prefetched {
    Prefetched {
        // One more than may be kept is read, to tell a full list by: the
        // build has a list's LIMIT written out, so it is NOTES_MAX + 1 here.
        notes: db.query_all(
            "SELECT id, name FROM notes WHERE visitor = ?1 ORDER BY added_at LIMIT 4",
            params![ctx.visitor],
        ),
    }
}

// [handle] .add_note
pub fn handle(ctx: &HandleCtx<NewNote, Prefetched>, db: &mut WriteDb) -> Status {
    if ctx.data.name.is_empty() {
        return Status::NameMissing;
    }
    if ctx.prefetched.notes.len() >= NOTES_MAX {
        return Status::TooMany;
    }
    db.execute(
        "INSERT INTO notes (id, visitor, name, pinned, parent, added_at) \
         VALUES (?1, ?2, ?3, ?4, ?5, ?6)",
        params![
            ctx.random.id("note"),
            ctx.visitor,
            ctx.data.name,
            i64::from(ctx.data.pinned),
            None::<Id>,
            ctx.now
        ],
        Written::default(),
    );
    Status::Ok
}

// [render] .add_note
pub fn render(ctx: &RenderCtx<NewNote, Prefetched, Status>, page: &mut Page) {
    match ctx.status {
        Status::Ok => {
            page.html(html!["<li>New</li>"], Place::Append("#notes"));
            let kept = ctx.prefetched.notes.len() + 1;
            page.sig(&[("message", (&ctx.data.name).into()), ("kept", kept.into())]);
        }
        Status::NameMissing => page.sig(&[("message", "A note needs a name.".into())]),
        Status::TooMany => page.sig(&[("message", "There is no room for another note.".into())]),
    }
}
