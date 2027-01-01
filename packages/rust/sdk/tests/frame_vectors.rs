//! Every frame of `packages/vectors/frames.json`, which the server's own
//! builders wrote: each the server sends, decoded by the SDK, its fields
//! the vector's and built again to the same bytes; each a process sends,
//! encoded by the SDK from the vector's fields, byte for byte (a `js`
//! item, which the SDK writes in its one canonical form, equal as JSON
//! and read by the server's rules), and read back by the server's rules.
//! Also `row_sets.bin`, every cell of it, and `worker_result_vectors.json`,
//! every end of a worker's run.

mod json;
mod wire;

use std::collections::BTreeMap;

use json::{Json, vector, vector_bytes};
use kissly::answer::{
    self, Declarations, Declared, Declined, Dispatch, Dispatches, Handle, Ready, Routed, Rows,
    Session, Writes,
};
use kissly::call::{self, Call, QueryAnswered};
use kissly::failure::Refusal;
use kissly::html::Html;
use kissly::items::{Given, Page, Place, ToGiven, page_read};
use kissly::protocol_generated::{
    FAILURE_PLACE_MAX, FAILURE_TEXT_MAX, FailureClass, ItemKind, ProcessRole, QueryMode,
    ResultFlag, RouteDecline,
};
use kissly::rows::{Cell, CellType};
use kissly::value::Value;
use kissly::{Id, Method};
use wire::WorkerResultRead;

/// A frame's fields by name.
struct Fields {
    name: String,
    bytes: Vec<u8>,
    fields: BTreeMap<String, Json>,
}

impl Fields {
    fn of(frame: Json) -> Fields {
        let mut fields = BTreeMap::new();
        for field in frame.get("fields").items() {
            fields.insert(field.get("name").str().to_owned(), field);
        }
        Fields {
            name: frame.get("name").str().to_owned(),
            bytes: frame.get("hex").hex(),
            fields,
        }
    }

    fn has(&self, name: &str) -> bool {
        self.fields.contains_key(name)
    }

    fn field(&self, name: &str) -> Json {
        *self
            .fields
            .get(name)
            .unwrap_or_else(|| panic!("{}: no field {name}", self.name))
    }

    fn int(&self, name: &str) -> u128 {
        self.field(name).get("value").u128()
    }

    fn i64(&self, name: &str) -> i64 {
        self.field(name).get("value").str().parse().expect("an i64")
    }

    /// A u128 written as 32 hex digits of the number.
    fn u128(&self, name: &str) -> u128 {
        u128::from_str_radix(self.field(name).get("value").str(), 16).expect("hex")
    }

    fn id(&self, name: &str) -> Option<Id> {
        Id::new(self.u128(name))
    }

    fn bytes(&self, name: &str) -> Vec<u8> {
        self.field(name).get("value").hex()
    }

    fn text(&self, name: &str) -> String {
        String::from_utf8(self.bytes(name)).expect("UTF-8")
    }

    /// The parameters of `prefix` (`...queries[0]`), its `parameter_count`
    /// of them.
    fn parameters(&self, prefix: &str) -> Vec<Value<'static>> {
        let count = self.int(&format!("{prefix}.parameter_count"));
        (0..count)
            .map(|index| self.parameter(&format!("{prefix}.parameters[{index}]")))
            .collect()
    }

    fn parameter(&self, prefix: &str) -> Value<'static> {
        let tag = self.int(&format!("{prefix}.tag"));
        let field = |kind: &str| format!("{prefix}.{kind}");
        match tag {
            1 => Value::Integer(self.i64(&field("integer"))),
            2 => {
                let bits = u64::from_str_radix(self.field(&field("float")).get("value").str(), 16);
                Value::Float(f64::from_bits(bits.expect("hex")))
            }
            3 => Value::Text(self.text(&field("text")).into()),
            4 => Value::Blob(self.bytes(&field("blob")).into()),
            5 => Value::Null,
            _ => panic!("{}: a parameter of tag {tag}", self.name),
        }
    }
}

fn frames() -> Vec<Fields> {
    let frames = vector("frames.json");
    assert!(frames.get("protocol_version").u128() == 32);
    frames
        .get("frames")
        .items()
        .into_iter()
        .map(Fields::of)
        .collect()
}

fn from(frame: &Fields, side: &str, over: &str) -> bool {
    let vectors = vector("frames.json").get("frames").items();
    let found = vectors
        .iter()
        .find(|each| each.get("name").str() == frame.name);
    let found = found.expect("the frame");
    found.get("from").str() == side && found.get("over").str() == over
}

#[test]
fn every_frame_is_checked() {
    let frames = frames();
    let mut checked = 0;
    for frame in &frames {
        if from(frame, "server", "requests") {
            server_request(frame);
        } else if from(frame, "server", "workers") {
            server_worker(frame);
        } else {
            process_frame(frame);
        }
        checked += 1;
    }
    assert!(checked == frames.len());
    assert!(checked == 33);
}

fn context_check(frame: &Fields, prefix: &str, context: &call::Context) {
    let field = |name: &str| format!("{prefix}.context.{name}");
    assert!(context.now_us == frame.i64_or_int(&field("now_us")));
    assert!(context.visitor == frame.id(&field("visitor")));
    assert!(context.user == frame.id(&field("user")));
    assert!(context.seed[..] == frame.bytes(&field("seed")));
    let page = context.call.map(|order| order.page);
    assert!(page == frame.id(&field("dispatch_page")));
    let order = context.call.map_or(0, |order| order.order.get());
    assert!(u128::from(order) == frame.int(&field("dispatch_order")));
}

impl Fields {
    fn i64_or_int(&self, name: &str) -> i64 {
        i64::try_from(self.int(name)).expect("an i64")
    }
}

fn server_request(frame: &Fields) {
    let (request_id, call) = call::call_read(&frame.bytes)
        .unwrap_or_else(|unread| panic!("{}: {:?}", frame.name, unread.refusal));
    assert!(u128::from(request_id) == frame.int("request_id"));
    assert!(
        wire::call_encode(request_id, &call) == frame.bytes,
        "{}",
        frame.name
    );
    match &call {
        Call::RoutePrefetch(call) => {
            context_check(frame, "route_prefetch", &call.context);
            let method = u8::try_from(frame.int("route_prefetch.method")).unwrap();
            assert!(call.method == Method::from_value(method).unwrap());
            assert!(call.target == frame.text("route_prefetch.path"));
            assert!(call.body == frame.text("route_prefetch.body"));
        }
        Call::HandleRender(call) => handle_render_check(frame, call),
        Call::SubmittedPrefetch(call) => {
            context_check(frame, "submitted_prefetch", &call.context);
            assert!(u128::from(call.operation) == frame.int("submitted_prefetch.operation"));
            assert!(call.id == frame.id("submitted_prefetch.id"));
            assert!(call.body == frame.text("submitted_prefetch.body"));
        }
    }
}

fn handle_render_check(frame: &Fields, call: &call::HandleRender<'_>) {
    context_check(frame, "handle_render", &call.context);
    assert!(u128::from(call.operation) == frame.int("handle_render.operation"));
    assert!(call.id == frame.id("handle_render.id"));
    let route_len = frame.int("handle_render.route_length");
    assert!(call.route.is_some() == (route_len > 0));
    if let Some(route) = &call.route {
        let method = u8::try_from(frame.int("handle_render.method")).unwrap();
        assert!(route.method == Method::from_value(method).unwrap());
        assert!(route.target == frame.text("handle_render.path"));
        let length = frame.int("handle_render.parameters_length");
        assert!(route.parameters.len() as u128 == length);
        assert!(route.parameters == route_parameters_of(frame));
    }
    assert!(call.body == frame.text("handle_render.body"));
    let mut packs_len = 0;
    for (index, name) in call.packs.iter().enumerate() {
        let prefix = format!("handle_render.packs[{index}]");
        assert!(name.len() as u128 == frame.int(&format!("{prefix}.name_length")));
        assert!(*name == frame.text(&format!("{prefix}.name")));
        packs_len += 1 + name.len();
    }
    assert!(packs_len as u128 == frame.int("handle_render.packs_length"));
    let count = frame.int("handle_render.row_set_count");
    assert!(call.row_sets.len() as u128 == count);
    for (set, rows) in call.row_sets.iter().enumerate() {
        rows_check(frame, &format!("handle_render.row_sets[{set}]"), rows);
    }
}

/// The route section's parameters, built from the vector's fields: the
/// SDK keeps them as the server wrote them.
fn route_parameters_of(frame: &Fields) -> Vec<u8> {
    let count = u8::try_from(frame.int("handle_render.query_count")).unwrap();
    let mut out = vec![count];
    for query in 0..count {
        let parameters = frame.parameters(&format!("handle_render.queries[{query}]"));
        out.push(u8::try_from(parameters.len()).unwrap());
        for parameter in &parameters {
            parameter.encode(&mut out);
        }
    }
    out
}

fn rows_check(frame: &Fields, prefix: &str, rows: &kissly::rows::RowSet<'_>) {
    let columns = frame.int(&format!("{prefix}.column_count"));
    assert!(rows.columns().len() as u128 == columns);
    for (index, column) in rows.columns().iter().enumerate() {
        assert!(*column == frame.text(&format!("{prefix}.columns[{index}].name")));
    }
    assert!(rows.len() as u128 == frame.int(&format!("{prefix}.row_count")));
    for row in 0..rows.len() {
        for (column, cell) in rows.row(row).iter().enumerate() {
            let at = format!("{prefix}.rows[{row}].cells[{column}]");
            let expected = frame.parameter(&at);
            let cell_value = match *cell {
                Cell::Null => Value::Null,
                Cell::Integer(value) => Value::Integer(value),
                Cell::Float(value) => Value::Float(value),
                Cell::Text(bytes) => Value::Text(String::from_utf8(bytes.to_vec()).unwrap().into()),
                Cell::Blob(bytes) => Value::Blob(bytes.to_vec().into()),
            };
            let same = match (&cell_value, &expected) {
                (Value::Float(a), Value::Float(b)) => a.to_bits() == b.to_bits(),
                _ => cell_value == expected,
            };
            assert!(same, "{at}");
        }
    }
}

fn server_worker(frame: &Fields) {
    if frame.int("tag") == 19 {
        let result = call::query_result_read(&frame.bytes).expect("a QUERY_RESULT");
        assert!(u128::from(result.request_id) == frame.int("request_id"));
        assert!(u128::from(result.query_id) == frame.int("query_result.query_id"));
        let again = wire::query_result_encode(&result);
        assert!(again == frame.bytes);
        let rows = match &result.answered {
            QueryAnswered::Rows(rows) => rows,
            QueryAnswered::Failed(fault, text) => {
                assert!(*fault as u128 == frame.int("query_result.outcome"));
                assert!(*text == frame.text("query_result.text"));
                return;
            }
        };
        rows_check(frame, "query_result", rows);
        let mut cells = rows.one().unwrap().unwrap();
        assert!(cells.cell::<i64>("inventory").unwrap() == 7);
        assert!(cells.cell::<Id>("id").unwrap().to_string() == "8f2c1b0a99e14d3f8a7b6c5d4e3f2a1b");
        cells.finish().unwrap();
        return;
    }
    let worker = call::worker_call_read(&frame.bytes).expect("a worker's CALL");
    assert!(u128::from(worker.request_id) == frame.int("request_id"));
    assert!(worker.worker == frame.text("name"));
    assert!(worker.id == frame.id("worker.id"));
    assert!(worker.body == frame.text("worker.body"));
    let again = wire::worker_call_encode(worker.request_id, worker.worker, worker.id, worker.body);
    assert!(again == frame.bytes);
}

fn process_frame(frame: &Fields) {
    let tag = frame.int("tag");
    let mut out = Vec::new();
    if tag == 32 {
        let role = u8::try_from(frame.int("ready.role")).unwrap();
        answer::ready(
            &mut out,
            &Ready {
                registry_checksum: u32::try_from(frame.int("ready.registry_checksum")).unwrap(),
                process: u64::try_from(frame.int("ready.process")).unwrap(),
                handlers_fingerprint: frame.u128("ready.handlers_fingerprint"),
                build_digest: frame.u128("ready.build_digest"),
                role: ProcessRole::from_value(role).unwrap(),
            },
        );
        assert!(out == frame.bytes, "{}", frame.name);
        assert!(
            u128::from(kissly::protocol_generated::PROTOCOL_VERSION) == frame.int("ready.version")
        );
        return;
    }
    if tag == 18 {
        let mode = QueryMode::from_value(u8::try_from(frame.int("query.mode")).unwrap()).unwrap();
        let parameters = frame.parameters("query");
        let request_id = u64::try_from(frame.int("request_id")).unwrap();
        let query_id = u16::try_from(frame.int("query.query_id")).unwrap();
        let sql = frame.text("query.sql");
        answer::query(&mut out, request_id, query_id, mode, &sql, &parameters).unwrap();
        assert!(out == frame.bytes, "{}", frame.name);
        return;
    }
    assert!(tag == 17);
    result_frame(frame);
}

fn result_frame(frame: &Fields) {
    let request_id = u64::try_from(frame.int("request_id")).unwrap();
    let flag = ResultFlag::from_value(u8::try_from(frame.int("flag")).unwrap()).unwrap();
    let workers = from(frame, "process", "workers");
    let mut out = Vec::new();
    match flag {
        ResultFlag::Failure => {
            let class = u8::try_from(frame.int("failure.class")).unwrap();
            let refusal = Refusal {
                class: FailureClass::from_value(class).unwrap(),
                text: frame.text("failure.text"),
                place: frame.text("failure.place"),
            };
            answer::failure(&mut out, request_id, &refusal);
        }
        ResultFlag::RouteDeclined => {
            let decline = u8::try_from(frame.int("route_declined.decline")).unwrap();
            let operation = u16::try_from(frame.int("route_declined.operation")).unwrap();
            let id;
            let declined = match RouteDecline::from_value(decline).unwrap() {
                RouteDecline::ReturnedNull => Declined::ReturnedNone(operation),
                RouteDecline::NoMatch => Declined::NoMatch,
                RouteDecline::IdMalformed => {
                    id = frame.text("route_declined.id");
                    Declined::IdMalformed(operation, &id)
                }
                // What a Rust route's type cannot return, so what this
                // SDK never writes: read by the server's rules alone.
                RouteDecline::ReturnedNothing => {
                    let (request, read_flag, data) = wire::result_read(&frame.bytes).unwrap();
                    assert!(request == request_id && read_flag == flag);
                    let (read, whose, id) = wire::route_declined_read(data).unwrap();
                    assert!(read as u8 == decline && whose == operation);
                    assert!(id == frame.text("route_declined.id"));
                    return;
                }
            };
            answer::route_declined(&mut out, request_id, declined);
        }
        ResultFlag::Success | ResultFlag::Rerouted if workers => {
            worker_result(frame, &mut out, request_id);
        }
        ResultFlag::Success | ResultFlag::Rerouted => {
            if frame.has("handle.status") {
                return handle_frame(frame, request_id);
            }
            if frame.has("route_result.operation") {
                route_result_frame(frame, &mut out, request_id, flag);
            } else {
                let declarations = declarations_of(frame, "declarations");
                answer::declarations(&mut out, request_id, &declarations).unwrap();
            }
        }
    }
    assert!(out == frame.bytes, "{}", frame.name);
    answer_read_back(frame, &out, workers);
}

fn worker_result(frame: &Fields, out: &mut Vec<u8>, request_id: u64) {
    let operation = u16::try_from(frame.int("worker_result.operation")).unwrap();
    let data = frame.text("worker_result.data");
    let id = frame.id("worker_result.id");
    answer::worker_named(out, request_id, operation, id, &data).unwrap();
}

fn declarations_of(frame: &Fields, prefix: &str) -> Declarations<'static> {
    let mut declarations = Declarations::new();
    let count = frame.int(&format!("{prefix}.query_count"));
    assert!(frame.int(&format!("{prefix}.key_count")) == count);
    for index in 0..count {
        let query = format!("{prefix}.queries[{index}]");
        let key = format!("{prefix}.keys[{index}]");
        let mode = u8::try_from(frame.int(&format!("{query}.mode"))).unwrap();
        assert!(frame.int(&format!("{key}.mode")) == u128::from(mode));
        let declared = Declared {
            key: frame.text(&format!("{key}.key")).leak(),
            mode: QueryMode::from_value(mode).unwrap(),
            sql: frame.text(&format!("{query}.sql")).leak(),
            parameters: frame.parameters(&query),
        };
        declarations.push(declared).unwrap();
    }
    declarations
}

fn route_result_frame(frame: &Fields, out: &mut Vec<u8>, request_id: u64, flag: ResultFlag) {
    let data = frame.text("route_result.body");
    let routed = Routed {
        operation: u16::try_from(frame.int("route_result.operation")).unwrap(),
        id: frame.id("route_result.id"),
        data: &data,
    };
    let declarations = declarations_of(frame, "route_result.declarations");
    let rerouted = flag == ResultFlag::Rerouted;
    answer::route_result(out, request_id, rerouted, &routed, &declarations, 4096).unwrap();
}

fn session_of(frame: &Fields) -> Session {
    let user = || frame.id("handle.session_user").expect("a user");
    match frame.int("handle.session") {
        0 => Session::None,
        1 => Session::SignIn(user()),
        2 => Session::SignOut,
        3 => Session::Revoke(user()),
        4 => Session::RevokeSignIn(user()),
        other => panic!("session {other}"),
    }
}

fn writes_of(frame: &Fields) -> Writes<'static> {
    let mut writes = Writes::new();
    for index in 0..frame.int("handle.write_count") {
        let prefix = format!("handle.writes[{index}]");
        let sql = frame.text(&format!("{prefix}.sql")).leak();
        let rows = format!("handle.rows[{index}]");
        let count = u32::try_from(frame.int(&format!("{rows}.count"))).unwrap();
        let rows = match frame.int(&format!("{rows}.kind")) {
            0 => Rows::Unsaid,
            1 => Rows::Count(count),
            2 => Rows::Any,
            other => panic!("rows kind {other}"),
        };
        writes.push(sql, frame.parameters(&prefix), rows).unwrap();
    }
    writes
}

fn dispatches_of(frame: &Fields) -> Dispatches<'static> {
    let mut dispatches = Dispatches::new(false);
    for index in 0..frame.int("handle.dispatch_count") {
        let prefix = format!("handle.dispatches[{index}]");
        let dispatch = Dispatch {
            worker: frame.text(&format!("{prefix}.name")).leak(),
            id: frame.id(&format!("{prefix}.id")).expect("an id"),
            data: frame.text(&format!("{prefix}.body")),
        };
        dispatches.push(dispatch).unwrap();
    }
    dispatches
}

/// The frame's items written on `page`, each through the call a render
/// makes.
fn page_write(frame: &Fields, page: &mut Page) {
    for index in 0..frame.int("handle.item_count") {
        let prefix = format!("handle.items[{index}]");
        let kind =
            ItemKind::from_value(u8::try_from(frame.int(&format!("{prefix}.kind"))).unwrap());
        let text = frame.text(&format!("{prefix}.bytes"));
        let (selector, markup) = text.split_once('\n').unwrap_or((&text, ""));
        let place = match kind.expect("a kind") {
            ItemKind::Html => {
                page.html(Html::trusted(text), Place::Ids);
                continue;
            }
            ItemKind::Append => Place::Append(selector),
            ItemKind::Prepend => Place::Prepend(selector),
            ItemKind::Before => Place::Before(selector),
            ItemKind::After => Place::After(selector),
            ItemKind::Remove => {
                page.remove(&text);
                continue;
            }
            ItemKind::Signals => {
                signals_write(page, &text);
                continue;
            }
            ItemKind::Js => {
                js_write(page, &text);
                continue;
            }
            ItemKind::Pack => unreachable!("items_of writes it"),
        };
        page.html(Html::trusted(markup), place);
    }
}

/// The signals of `text`, each given at its own type.
fn signals_write(page: &mut Page, text: &str) {
    let document = kissly::json::read(text.as_bytes(), kissly::json::Place::Data).unwrap();
    let mut values: Vec<(&str, Given<'_>)> = Vec::new();
    for (name, value) in document.root().members().unwrap() {
        let given = if let Some(flag) = value.bool() {
            flag.into()
        } else if let Some(integer) = value.i64() {
            integer.into()
        } else if let Some(text) = value.str() {
            text.into()
        } else {
            value.f64().unwrap().into()
        };
        values.push((name.str().unwrap(), given));
    }
    let lent: Vec<(&str, &dyn ToGiven)> = values
        .iter()
        .map(|(name, value)| (*name, value as _))
        .collect();
    page.sig(&lent);
}

fn js_write(page: &mut Page, text: &str) {
    let document = kissly::json::read(text.as_bytes(), kissly::json::Place::Data).unwrap();
    let root = document.root();
    let values: Vec<(&str, Given<'_>)> = root
        .get("values")
        .unwrap()
        .members()
        .unwrap()
        .map(|(name, value)| (name.str().unwrap(), value.into()))
        .collect();
    let lent: Vec<(&str, &dyn ToGiven)> = values
        .iter()
        .map(|(name, value)| (*name, value as _))
        .collect();
    page.run(root.text("code").unwrap(), &lent);
}

/// The items of a frame as the SDK writes them.
fn items_of(frame: &Fields) -> Vec<(ItemKind, String)> {
    // No item: no render ran (a cron's run, a submitted action).
    if frame.int("handle.item_count") == 0 {
        return Vec::new();
    }
    // Owed (surface_exceptions.json): the SDK has no `page.pack` yet, so
    // the item's bytes are the vector's, in the SDK's answer.
    if frame.int("handle.items[0].kind") == u128::from(ItemKind::Pack as u8) {
        assert!(frame.int("handle.item_count") == 1);
        return vec![(ItemKind::Pack, frame.text("handle.items[0].bytes"))];
    }
    page_read(|page| page_write(frame, page)).unwrap()
}

/// Owed: the SDK has no `packDelete` yet, and writes that it deletes
/// none. The frame's deletes, from its fields, in the place of that.
fn deletes_splice(frame: &Fields, out: &mut Vec<u8>) {
    let count = u8::try_from(frame.int("handle.delete_count")).unwrap();
    let at = frame.field("handle.delete_count").get("at").usize();
    let mut deletes = vec![count];
    for index in 0..count {
        let name = frame.bytes(&format!("handle.deletes[{index}].name"));
        deletes.push(u8::try_from(name.len()).unwrap());
        deletes.extend_from_slice(&name);
    }
    assert!(out[at] == 0);
    out.splice(at..=at, deletes);
}

/// The frame as the SDK writes it: the vector's, with a js item's bytes
/// the SDK's own, which must be the same JSON.
fn handle_frame_expected(frame: &Fields, items: &[(ItemKind, &str)]) -> Vec<u8> {
    let mut expected = frame.bytes.clone();
    for (index, (kind, ours)) in items.iter().enumerate().rev() {
        if *kind != ItemKind::Js {
            continue;
        }
        let name = format!("handle.items[{index}].bytes");
        let at = frame.field(&name).get("at").usize();
        let theirs = frame.bytes(&name);
        // The bytes replaced are the field's: the frame holds them, after
        // their length.
        let length = u32::try_from(theirs.len()).unwrap().to_be_bytes();
        assert!(expected[at - 4..at] == length, "{}: {name}", frame.name);
        assert!(
            expected[at..][..theirs.len()] == theirs[..],
            "{}: {name}",
            frame.name
        );
        let a = kissly::json::read(&theirs, kissly::json::Place::Data).unwrap();
        let b = kissly::json::read(ours.as_bytes(), kissly::json::Place::Data).unwrap();
        assert!(a.root() == b.root(), "{}: the js item, as JSON", frame.name);
        let mut item = u32::try_from(ours.len()).unwrap().to_be_bytes().to_vec();
        item.extend_from_slice(ours.as_bytes());
        expected.splice(at - 4..at + theirs.len(), item);
    }
    expected
}

fn handle_frame(frame: &Fields, request_id: u64) {
    let status = frame.text("handle.status");
    let handle = Handle {
        status: &status,
        session: session_of(frame),
        keep: frame.int("handle.keep") == 1,
        writes: writes_of(frame),
        dispatches: dispatches_of(frame),
    };
    let written = items_of(frame);
    let items: Vec<(ItemKind, &str)> = written
        .iter()
        .map(|(kind, text)| (*kind, text.as_str()))
        .collect();
    let mut out = Vec::new();
    answer::handle(&mut out, request_id, &handle, &items).unwrap();
    deletes_splice(frame, &mut out);
    assert!(
        out == handle_frame_expected(frame, &items),
        "{}",
        frame.name
    );
    answer_read_back(frame, &out, false);
}

/// The SDK's frame, read by the server's rules for its kind.
fn answer_read_back(frame: &Fields, out: &[u8], workers: bool) {
    let (request_id, flag, data) = wire::result_read(out).expect("a RESULT");
    assert!(u128::from(request_id) == frame.int("request_id"));
    if workers {
        assert!(
            wire::worker_result_read(flag, data).is_some(),
            "{}",
            frame.name
        );
        return;
    }
    let read = match flag {
        ResultFlag::Failure => wire::failure_read(data).is_some(),
        ResultFlag::RouteDeclined => wire::route_declined_read(data).is_some(),
        _ if frame.has("handle.status") => wire::handle_read(data).is_some(),
        _ if frame.has("route_result.operation") => wire::route_result_read(data).is_some(),
        _ => {
            let mut bytes = wire::Bytes::new(data);
            wire::declarations_read(&mut bytes).is_some() && bytes.done()
        }
    };
    assert!(read, "{}: read back", frame.name);
}

#[test]
fn row_sets_bin() {
    let bytes = vector_bytes("row_sets.bin");
    // As a QUERY_RESULT carries it.
    let mut frame = vec![19, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0];
    frame.extend_from_slice(&bytes);
    let result = call::query_result_read(&frame).expect("read to its end");
    let QueryAnswered::Rows(rows) = &result.answered else {
        panic!("rows")
    };
    assert!(rows.columns() == ["id", "name", "price", "data", "score", "note"]);
    assert!(rows.len() == 4);
    assert!(
        rows.row(0)[..4]
            == [
                Cell::Integer(42),
                Cell::Text(b"Widget"),
                Cell::Integer(-1),
                Cell::Blob(&[0xde, 0xad])
            ]
    );
    // 3.14, as the server wrote it (not π).
    assert!(rows.row(0)[4] == Cell::Float(f64::from_bits(0x4009_1eb8_51eb_851f)));
    assert!(rows.row(0)[5] == Cell::Null);
    assert!(
        rows.row(1)[..4]
            == [
                Cell::Integer(0),
                Cell::Text(b""),
                Cell::Integer(999),
                Cell::Blob(b"")
            ]
    );
    let Cell::Float(score) = rows.row(1)[4] else {
        panic!("a float")
    };
    assert!(score.to_bits() == (-0.0f64).to_bits());
    assert!(rows.row(1)[5] == Cell::Text(b"b"));
    assert!(
        rows.row(2)
            == [
                Cell::Integer(7),
                Cell::Null,
                Cell::Float(2.5),
                Cell::Null,
                Cell::Null,
                Cell::Null
            ]
    );
    assert!(
        rows.row(3)[..5]
            == [
                Cell::Integer(8),
                Cell::Null,
                Cell::Null,
                Cell::Null,
                Cell::Null
            ]
    );
    let Cell::Text(note) = rows.row(3)[5] else {
        panic!("text")
    };
    assert!(note.len() == 65_535);
    assert!(
        note.iter()
            .enumerate()
            .all(|(index, byte)| *byte == b'a' + (index % 26) as u8)
    );

    // Read into fields of each type the SDK reads.
    let mut cells = rows.cells(2);
    assert!(cells.cell::<i64>("id").unwrap() == 7);
    assert!(cells.cell::<Option<String>>("name").unwrap().is_none());
    assert!(cells.cell::<f64>("price").unwrap() == 2.5);
    assert!(cells.cell::<Option<Vec<u8>>>("data").unwrap().is_none());
    assert!(cells.cell::<Option<f64>>("score").unwrap().is_none());
    assert!(cells.cell::<Option<String>>("note").unwrap().is_none());
    cells.finish().unwrap();
    // `price` is an integer in one row and a float in another: a field
    // of one type reads one of them.
    assert!(i64::from_cell(rows.row(0)[2]).unwrap() == -1);
    assert!(i64::from_cell(rows.row(2)[2]).is_err());
    assert!(rows.one().is_err()); // Four rows for a query of one.
    assert!(wire::query_result_encode(&result) == frame);
}

/// `worker_result_vectors.json`: each end of a run the server takes, read
/// by its rules as the vector says and written by the SDK to the same
/// bytes; and what those rules refuse.
#[test]
fn every_end_of_a_workers_run() {
    let (mut taken, mut refused) = (0, 0);
    for row in vector("worker_result_vectors.json").items() {
        // From the flag on: the tag and the request id come before.
        let end = row.get("hex").hex();
        let read = end.split_first().and_then(|(flag, data)| {
            let flag = ResultFlag::from_value(*flag)?;
            wire::worker_result_read(flag, data)
        });
        if row.has("result") {
            let name = row.get("name").str();
            let read = read.expect(name);
            worker_end_check(name, row.get("result"), &read, &end);
            taken += 1;
        } else {
            assert!(row.get("refused").bool() && read.is_none());
            refused += 1;
        }
    }
    assert!(taken >= 10 && refused >= 20, "{taken} {refused}");
}

fn worker_end_check(name: &str, result: Json, read: &WorkerResultRead, end: &[u8]) {
    let text = |key: &str| result.get(key).str();
    let mut out = Vec::new();
    match read {
        WorkerResultRead::None => {
            // Read by the server, as a failed run; no run of this SDK
            // can end so (`Named`), and nothing here writes it.
            assert!(text("kind") == "none", "{name}");
            return;
        }
        WorkerResultRead::Named { operation, .. } => {
            let id = u128::from_str_radix(text("id"), 16).expect("hex");
            let expected = WorkerResultRead::Named {
                operation: u16::try_from(result.get("operation").u128()).unwrap(),
                id,
                data: text("data").into(),
            };
            assert!(text("kind") == "named" && *read == expected, "{name}");
            // The server takes any JSON; the SDK writes a struct's alone.
            if !text("data").starts_with('{') {
                return;
            }
            answer::worker_named(&mut out, 1, *operation, Id::new(id), text("data")).unwrap();
        }
        WorkerResultRead::Failed(failure) => {
            assert!(text("kind") == "failed", "{name}");
            assert!(failure.class.name() == text("class"), "{name}");
            assert!(failure.place == text("place"), "{name}");
            assert!(failure.text == text("data"), "{name}");
            let refusal = Refusal {
                class: failure.class,
                text: failure.text.clone(),
                place: failure.place.clone(),
            };
            answer::failure(&mut out, 1, &refusal);
        }
    }
    assert!(out[9..] == *end, "{name}");
}

#[test]
fn the_cut_of_a_failure() {
    let mut out = Vec::new();
    let mut refusal = Refusal::threw(format!("{}é", "x".repeat(FAILURE_TEXT_MAX - 1)));
    // One character more than the place's limit, at its start.
    refusal.place = format!("é{}/a.rs:7", "d".repeat(FAILURE_PLACE_MAX - 8));
    assert!(refusal.place.len() == FAILURE_PLACE_MAX + 1);
    answer::failure(&mut out, 1, &refusal);
    let (_, flag, data) = wire::result_read(&out).unwrap();
    assert!(flag == ResultFlag::Failure);
    let read = wire::failure_read(data).unwrap();
    assert!(read.class == FailureClass::Threw);
    // An é that does not fit whole is dropped whole: the text's end, the
    // place's start.
    assert!(read.text == "x".repeat(FAILURE_TEXT_MAX - 1));
    assert!(read.place == refusal.place["é".len()..]);
    assert!(data.len() == 1 + 2 + FAILURE_PLACE_MAX - 1 + 2 + FAILURE_TEXT_MAX - 1);
}
