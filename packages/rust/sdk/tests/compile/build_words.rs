// expect: ok
//
// The Rust that the words of the build's errors show a developer, so that
// each of them is compiled: a test of `src/build_diagnostic_rust.zig` finds
// every piece of Rust they show in this file, white space aside, with any
// name where they say `{name}`. What a piece needs round it is round it
// here.
#![deny(warnings)]
#![allow(dead_code, unused_variables)]

// A file's use of the two modules of names.
pub mod uses {
    #[allow(unused_imports)]
    use crate::action;
    #[allow(unused_imports)]
    use crate::worker;
}

// A struct one file declares and another brings in.
pub mod list_items {
    use kissly::prelude::*;

    pub struct ItemRow { pub id: Id, pub name: String }
}

pub mod brought {
    #[allow(unused_imports)]
    use crate::list_items::ItemRow;
    #[allow(unused_imports)]
    use crate::orders::NewOrder;
}

pub mod orders {
    use kissly::prelude::*;

    use crate::{action, worker};

    pub struct NewOrder { name: String }
    struct Row { id: Id, name: String }
    pub struct Prefetched { order: Option<Row> }
    pub struct Lists {
        rows: Vec<Row>,
        due: Vec<Row>,
    }
    pub enum Status { Ok, SoldOut }

    pub fn route(req: &Request) -> Option<Routed<NewOrder>> {
        let name = req.param("order_id")?;
        Some(Routed::new(NewOrder { name: name.to_owned() }).id(req.param("id")?))
    }

    pub fn prefetch(ctx: &PrefetchCtx<NewOrder>, db: &mut PrefetchDb) -> Prefetched {
        Prefetched { order: db.query("SELECT id, name FROM orders WHERE id = ?1", params![ctx.id]) }
    }

    pub fn lists(ctx: &PrefetchCtx<NewOrder>, db: &mut PrefetchDb) -> Lists {
        Lists {
            rows: db.query_all("SELECT id, name FROM orders LIMIT 50", params![]),
            due: db.query_all("SELECT id FROM orders WHERE due_at < ?1 LIMIT 50", params![ctx.now]),
        }
    }

    // Of a cron, and of an action with no data.
    pub fn sweep(ctx: &HandleCtx<NoData, Prefetched>, db: &mut WriteDb) -> Status {
        let any = Written { rows: Rows::Any };
        db.execute("DELETE FROM orders WHERE due_at < ?1", params![ctx.now], any);
        Status::Ok
    }

    pub fn typed(ctx: &HandleCtx<Data, Prefetched>, db: &mut WriteDb) -> Outcome<Status> {
        db.execute(
            "UPDATE orders SET paid = 1 WHERE id = ?1",
            params![ctx.id],
            Written { rows: Rows::Count(1) }
        );
        db.execute(
            "INSERT INTO codes (code) VALUES (?1)",
            params![ctx.random.int("code", 1000000)],
            Written::default()
        );
        let id = ctx.id.expect("the route gives an id");
        let data = Data {};
        db.dispatch(worker::charge_payment, id, &data);
        Outcome::new(Status::SoldOut).keep()
    }

    pub fn live(ctx: &LiveHandleCtx<Data, Prefetched>) -> Status {
        Status::Ok
    }

    #[allow(unused)]
    pub struct Data {}

    pub fn charge(ctx: &WorkerCtx<Data>, db: &mut WorkerDb) -> Named {
        let found = db.query::<Row>("SELECT id, name FROM orders WHERE id = ?1", params![ctx.id]);
        assert!(found.is_ok());
        let data = Data {};
        Named::action(action::payment_done, ctx.id, data)
    }

    pub mod __sdk {
        use super::{Data, Row};
        use kissly::__sdk_glue as glue;

        impl glue::Row for Row {
            fn read(c: &mut glue::Cells) -> Result<Row, glue::ReadError> {
                Ok(Row { id: glue::cell(c, "id")?, name: glue::cell(c, "name")? })
            }
        }
        pub fn data_write(_: &Data, _: &mut glue::Out) {}
    }
}

// A [handle] that decides nothing.
pub mod nothing {
    use kissly::prelude::*;

    pub struct Prefetched {}
    pub enum Status { Ok }

    pub fn handle(_: &HandleCtx<NoData, Prefetched>, _: &mut WriteDb) -> Status { Status::Ok }
}

// The function under an annotation.
pub mod declared {
    pub fn name() {}
}

// What a page's words show.
pub mod pages {
    use kissly::prelude::*;

    const MERGE: &str = "{{first_name}}";

    pub fn parts(title: &str, name: &str, hidden: bool, dark: bool, sign: &str) -> Vec<Html> {
        let value = name;
        let style = if dark { "/assets/dark.css" } else { "/assets/light.css" };
        assert!(sign == "<");
        vec![
            html!["<p title=\"", title, "\">"],
            if hidden { html![" hidden"] } else { html![] },
            html!["<script type=\"kissly\">sig name = ", name, ";</script>"],
            html!["sig name = ", value, ";"],
            html!["<link href=\"", style, "\">", MERGE, "<br>", "\x3c"],
        ]
    }

    pub fn code(page: &mut Page, url: &str, next: &str, other: &str) {
        page.run("location.assign(url)", &[("url", &url)]);
        page.run("location.assign(url)", &[("url", &next)]);
        page.run("say(name)", &[("name", &other)]);
    }
}

#[allow(non_upper_case_globals)]
pub mod worker {
    use kissly::__sdk_glue as glue;
    pub const charge_payment: kissly::Worker<crate::orders::Data> =
        glue::worker_name("charge_payment", crate::orders::__sdk::data_write);
}

#[allow(non_upper_case_globals)]
pub mod action {
    use kissly::__sdk_glue as glue;
    pub const payment_done: kissly::Action<crate::orders::Data> =
        glue::action_name("payment_done", crate::orders::__sdk::data_write);
}
