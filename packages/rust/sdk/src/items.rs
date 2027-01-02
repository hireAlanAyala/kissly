//! What a render writes: one ordered list of items, which the browser
//! applies in order (protocol 19 and 23; `protocol.zig`, `ItemKind`):
//!
//! - `html`: markup, put in place by its elements' ids;
//! - `append`, `prepend`, `before`, `after`: markup put at that place of
//!   the one element a selector names: the selector, a line feed, then
//!   the markup;
//! - `remove`: the element a selector names, taken away;
//! - `signals`: one line of JSON, an object of names to a boolean, a
//!   finite number or a string;
//! - `js`: one line of JSON, `{"code":...,"values":{...}}`.
//!
//! A render is given its `Page` and writes on it; the SDK makes the page
//! and reads its items. Each call is checked against what the server
//! takes (`item_check` in `sidecar_answer.zig`): markup with no control
//! byte but TAB, LF and CR; a selector of 1 to `SELECTOR_MAX` bytes with
//! no control byte; JSON written by `kissly::json`'s writer for the
//! item's place, so with `<`, DEL, U+2028 and U+2029 escaped and at most
//! `JSON_DEPTH_MAX` deep; and the list's limits, `ITEMS_MAX` items and
//! `PAGE_MAX` bytes of markup. A call refused fails the render there, at
//! the developer's line, as a call of `db`'s does (`db::refuse`): class
//! `limit` for a limit, `threw` for the rest.

use std::borrow::Cow;

use crate::boundary::{Boundary, Phase};
use crate::db::refuse;
use crate::failure::Refusal;
use crate::html::Html;
use crate::id::Id;
use crate::json::{Kind, Place as JsonPlace, Shape, Value, WriteError, Writer};
use crate::protocol_generated::{ITEMS_MAX, ItemKind, JSON_DEPTH_MAX, PAGE_MAX, SELECTOR_MAX};

/// One item: its kind, and the bytes the answer carries.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct Item {
    pub kind: ItemKind,
    pub text: String,
}

/// Where markup goes (`page.html`): in place by its elements' ids, which
/// is `Place::Ids`, or beside the one element a selector names.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Place<'a> {
    /// Each element in the place of the page's element with its id.
    Ids,
    /// Inside the element, last.
    Append(&'a str),
    /// Inside the element, first.
    Prepend(&'a str),
    /// Next to the element, before it.
    Before(&'a str),
    /// Next to the element, after it.
    After(&'a str),
}

/// A value given to the browser by name (`page.sig`, `page.run`), as
/// the SDK holds it. A render lends its values with `&`, as `params!`
/// borrows (`ToGiven`). An `Option` is its value, or null for `None`; an
/// `Id` is its 32 hex digits as text.
///
/// ```
/// # use kissly::prelude::*;
/// # pub struct Prefetched { title: String, note: Option<String> }
/// # pub enum Status { Ok }
/// pub fn render(ctx: &RenderCtx<NoData, Prefetched, Status>, page: &mut Page) {
///     let Prefetched { title, note } = &ctx.prefetched;
///     page.sig(&[("message", title), ("kept", &4)]);
///     page.run("show(id, note)", &[("id", &ctx.id), ("note", note)]);
/// }
/// ```
#[derive(Clone, Debug, PartialEq)]
pub enum Given<'a> {
    /// No value: refused by `page.sig`.
    Null,
    Bool(bool),
    /// A whole number, of an `i64`'s range: one outside it is refused by
    /// the call it is given to.
    Int(i128),
    /// A float: NaN and the infinities are refused.
    Float(f64),
    Text(Cow<'a, str>),
    /// JSON that was read (a request's body), whole: at most 14 deep in
    /// `page.run`, and a boolean, a number or a string in `page.sig`.
    Json(Value<'a>),
}

/// What a value given to the browser by name can be lent from: a
/// boolean, a whole number, an `f64`, text, an `Id`, JSON that was read,
/// an `Option` of one, or a reference to one. Only the SDK implements it.
///
/// ```
/// # use kissly::prelude::*;
/// # fn written(page: &mut Page, message: &String, id: Option<Id>) {
/// page.sig(&[("name", &""), ("message", message), ("count", &(message.len() + 1))]);
/// page.run("show(id)", &[("id", &id)]);
/// # }
/// ```
#[diagnostic::on_unimplemented(
    message = "`{Self}` cannot be given to the browser by name",
    note = "a value of page.sig or page.run is lent with `&`: a bool, a whole number, an \
            f64, a str or String, an Id, JSON that was read, or an Option of one"
)]
pub trait ToGiven: sealed::Sealed {
    #[doc(hidden)]
    fn given(&self) -> Given<'_>;
}

mod sealed {
    pub trait Sealed {}
}

macro_rules! copied_given {
    ($($Type:ty),*) => {$(
        impl sealed::Sealed for $Type {}

        impl ToGiven for $Type {
            fn given(&self) -> Given<'_> {
                (*self).into()
            }
        }
    )*};
}

copied_given!(bool, i64, i32, u32, usize, f64, Id);

/// The other integer types: each is of an `i128`'s range, and the call it
/// is given to refuses one outside an `i64`'s.
macro_rules! integer_given {
    ($($Integer:ty),*) => {$(
        impl sealed::Sealed for $Integer {}

        impl ToGiven for $Integer {
            fn given(&self) -> Given<'_> {
                Given::Int(i128::try_from(*self).expect("an integer of at most 64 bits"))
            }
        }
    )*};
}

integer_given!(i8, i16, isize, u8, u16, u64);

impl sealed::Sealed for str {}

impl ToGiven for str {
    fn given(&self) -> Given<'_> {
        self.into()
    }
}

impl sealed::Sealed for String {}

impl ToGiven for String {
    fn given(&self) -> Given<'_> {
        self.into()
    }
}

impl sealed::Sealed for Value<'_> {}

impl ToGiven for Value<'_> {
    fn given(&self) -> Given<'_> {
        Given::Json(*self)
    }
}

impl sealed::Sealed for Given<'_> {}

impl ToGiven for Given<'_> {
    fn given(&self) -> Given<'_> {
        self.clone()
    }
}

impl<T: ToGiven> sealed::Sealed for Option<T> {}

impl<T: ToGiven> ToGiven for Option<T> {
    fn given(&self) -> Given<'_> {
        self.as_ref().map_or(Given::Null, ToGiven::given)
    }
}

impl<T: ToGiven + ?Sized> sealed::Sealed for &T {}

impl<T: ToGiven + ?Sized> ToGiven for &T {
    fn given(&self) -> Given<'_> {
        (**self).given()
    }
}

impl From<bool> for Given<'_> {
    fn from(value: bool) -> Self {
        Given::Bool(value)
    }
}

impl From<i64> for Given<'_> {
    fn from(value: i64) -> Self {
        Given::Int(value.into())
    }
}

impl From<i32> for Given<'_> {
    fn from(value: i32) -> Self {
        Given::Int(value.into())
    }
}

impl From<u32> for Given<'_> {
    fn from(value: u32) -> Self {
        Given::Int(value.into())
    }
}

impl From<usize> for Given<'_> {
    fn from(value: usize) -> Self {
        Given::Int(i128::try_from(value).expect("a usize is at most 64 bits"))
    }
}

impl From<f64> for Given<'_> {
    fn from(value: f64) -> Self {
        Given::Float(value)
    }
}

impl<'a> From<&'a str> for Given<'a> {
    fn from(value: &'a str) -> Self {
        Given::Text(Cow::Borrowed(value))
    }
}

impl<'a> From<&'a String> for Given<'a> {
    fn from(value: &'a String) -> Self {
        Given::Text(Cow::Borrowed(value))
    }
}

impl From<String> for Given<'_> {
    fn from(value: String) -> Self {
        Given::Text(Cow::Owned(value))
    }
}

impl From<Id> for Given<'_> {
    fn from(value: Id) -> Self {
        Given::Text(Cow::Owned(value.to_string()))
    }
}

impl<'a> From<Value<'a>> for Given<'a> {
    fn from(value: Value<'a>) -> Self {
        Given::Json(value)
    }
}

impl<'a, T: Into<Given<'a>>> From<Option<T>> for Given<'a> {
    fn from(value: Option<T>) -> Self {
        value.map_or(Given::Null, Into::into)
    }
}

/// A render's page: what it writes, in order. Only the SDK makes one,
/// and gives it to the render.
#[derive(Debug)]
pub struct Page {
    items: Vec<Item>,
    /// The bytes of its markup: html items and placements.
    markup_bytes: usize,
    /// One of its items is a whole document.
    document: bool,
}

impl Page {
    pub(crate) fn new() -> Page {
        Page {
            items: Vec::new(),
            markup_bytes: 0,
            document: false,
        }
    }

    /// Markup, put at `place`. A whole document (it begins with
    /// `<!doctype` or `<html`) is the only markup of its page, and goes
    /// at `Place::Ids`.
    ///
    /// ```
    /// # use kissly::prelude::*;
    /// # pub struct AddTodo { title: String }
    /// # pub enum Status { Ok, Taken }
    /// pub fn render(ctx: &RenderCtx<AddTodo, (), Status>, page: &mut Page) {
    ///     match ctx.status {
    ///         Status::Ok => {
    ///             page.html(html!["<p id=\"said\">Added.</p>"], Place::Ids);
    ///             page.html(html!["<li>", ctx.data.title, "</li>"], Place::Append("#todos"));
    ///         }
    ///         Status::Taken => {
    ///             page.html(html!["<p id=\"said\">It is there.</p>"], Place::Ids);
    ///         }
    ///     }
    /// }
    /// ```
    #[track_caller]
    pub fn html(&mut self, markup: Html, place: Place<'_>) {
        if let Err(refusal) = self.html_write(markup, place) {
            refuse(refusal);
        }
    }

    /// The one element `selector` names, taken away.
    #[track_caller]
    pub fn remove(&mut self, selector: &str) {
        let checked = selector_check(selector);
        if let Err(refusal) = checked.and_then(|()| self.push(ItemKind::Remove, selector.into())) {
            refuse(refusal);
        }
    }

    /// New values for signals, by name: each a boolean, a finite number
    /// or a text.
    #[track_caller]
    pub fn sig(&mut self, values: &[(&str, &dyn ToGiven)]) {
        let values = lent(values);
        let written = signals_json(&values);
        if let Err(refusal) = written.and_then(|json| self.push(ItemKind::Signals, json)) {
            refuse(refusal);
        }
    }

    /// Code the browser runs at its turn, fixed in the source, with the
    /// values beside it by name, each a name the code reads.
    #[track_caller]
    pub fn run(&mut self, code: &str, values: &[(&str, &dyn ToGiven)]) {
        let values = lent(values);
        let written = js_json(code, &values);
        if let Err(refusal) = written.and_then(|json| self.push(ItemKind::Js, json)) {
            refuse(refusal);
        }
    }

    /// The list, once the render has returned: refused when nothing was
    /// written, which shows the visitor nothing.
    pub(crate) fn into_items(self) -> Result<Vec<Item>, Refusal> {
        if self.items.is_empty() {
            return Err(Refusal::threw("the render wrote nothing on its page"));
        }
        assert!(self.items.len() <= ITEMS_MAX);
        assert!(self.markup_bytes <= PAGE_MAX as usize);
        Ok(self.items)
    }

    fn html_write(&mut self, markup: Html, place: Place<'_>) -> Result<(), Refusal> {
        let (kind, selector) = match place {
            Place::Ids => (ItemKind::Html, None),
            Place::Append(selector) => (ItemKind::Append, Some(selector)),
            Place::Prepend(selector) => (ItemKind::Prepend, Some(selector)),
            Place::Before(selector) => (ItemKind::Before, Some(selector)),
            Place::After(selector) => (ItemKind::After, Some(selector)),
        };
        let document = document_is(markup.as_str());
        if let Some(selector) = selector {
            selector_check(selector)?;
            if document {
                return Err(Refusal::threw(
                    "a whole document (markup that begins with <!doctype or <html) is not placed",
                ));
            }
        }
        let bytes = self.markup_check(markup.as_str(), document)?;
        let text = match selector {
            None => markup.into_string(),
            Some(selector) => format!("{selector}\n{}", markup.as_str()),
        };
        self.push(kind, text)?;
        self.markup_bytes = bytes;
        self.document |= document;
        Ok(())
    }

    /// The page's bytes of markup with `markup`, or why it is refused.
    fn markup_check(&self, markup: &str, document: bool) -> Result<usize, Refusal> {
        let control = markup.bytes().position(|byte| {
            (byte < 0x20 && !matches!(byte, b'\t' | b'\n' | b'\r')) || byte == 0x7f
        });
        if let Some(at) = control {
            return Err(Refusal::threw(format!(
                "markup holds the control byte 0x{:02x} at {at}; it holds none but tab, line \
                 feed and carriage return",
                markup.as_bytes()[at]
            )));
        }
        let markup_any = self.items.iter().any(|item| markup_is(item.kind));
        if self.document || (document && markup_any) {
            return Err(Refusal::threw(
                "a whole document (markup that begins with <!doctype or <html) is the only \
                 markup of its page",
            ));
        }
        let bytes = self.markup_bytes + markup.len();
        if bytes > PAGE_MAX as usize {
            return Err(Refusal::limit(format!(
                "the page's markup would be {bytes} bytes; the most a response carries is \
                 {PAGE_MAX} (page_max)"
            )));
        }
        Ok(bytes)
    }

    fn push(&mut self, kind: ItemKind, text: String) -> Result<(), Refusal> {
        if self.items.len() == ITEMS_MAX {
            return Err(Refusal::limit(format!(
                "item {} of the page; a render writes at most {ITEMS_MAX} (items_max)",
                ITEMS_MAX + 1
            )));
        }
        self.items.push(Item { kind, text });
        Ok(())
    }
}

/// What `render` writes on a page of its own, inside the failure
/// boundary: for the tests outside the crate, which cannot make a page
/// or read one (`__sdk_glue`).
#[doc(hidden)]
pub fn page_read(render: impl FnOnce(&mut Page)) -> Result<Vec<(ItemKind, String)>, Refusal> {
    let items = Boundary::requests(&[], false).run(Phase::Render, "page", || {
        let mut page = Page::new();
        render(&mut page);
        page.into_items()
    })?;
    Ok(items
        .into_iter()
        .map(|item| (item.kind, item.text))
        .collect())
}

fn markup_is(kind: ItemKind) -> bool {
    !matches!(kind, ItemKind::Js | ItemKind::Signals | ItemKind::Remove)
}

/// Markup that begins, after white space, with `<!doctype` or `<html`.
fn document_is(markup: &str) -> bool {
    let start = markup.trim_start().as_bytes();
    let begins =
        |word: &[u8]| start.len() >= word.len() && start[..word.len()].eq_ignore_ascii_case(word);
    begins(b"<!doctype") || begins(b"<html")
}

fn selector_check(selector: &str) -> Result<(), Refusal> {
    if selector.is_empty() {
        return Err(Refusal::threw(
            "the selector is empty; it names the one element to change",
        ));
    }
    if selector.len() > SELECTOR_MAX {
        return Err(Refusal::limit(format!(
            "the selector is {} bytes; a selector is at most {SELECTOR_MAX} (selector_max)",
            selector.len()
        )));
    }
    if let Some(at) = selector
        .bytes()
        .position(|byte| byte < 0x20 || byte == 0x7f)
    {
        return Err(Refusal::threw(format!(
            "the selector holds a control byte at {at}"
        )));
    }
    Ok(())
}

/// A `signals` item: names to a boolean, a finite number or a string.
/// The values as the SDK holds them, each read from what lent it.
fn lent<'a>(values: &'a [(&'a str, &'a dyn ToGiven)]) -> Vec<(&'a str, Given<'a>)> {
    values
        .iter()
        .map(|(name, value)| (*name, value.given()))
        .collect()
}

fn signals_json(values: &[(&str, Given<'_>)]) -> Result<String, Refusal> {
    let mut writer = Writer::new(JsonPlace::Item(Shape::Signals));
    writer.begin_object().expect("an object is one deep");
    for (name, value) in values {
        let refused = match value {
            Given::Null => Some("null"),
            Given::Json(json) => match json.kind() {
                Kind::Null => Some("null"),
                Kind::Array => Some("an array"),
                Kind::Object => Some("an object"),
                Kind::Bool | Kind::Number | Kind::String => None,
            },
            Given::Bool(_) | Given::Int(_) | Given::Float(_) | Given::Text(_) => None,
        };
        if let Some(kind) = refused {
            return Err(Refusal::threw(format!(
                "{name:?} is {kind}, which is no signal's value: a signal is a boolean, a \
                 number or a text"
            )));
        }
        member_write(&mut writer, name, value)?;
    }
    writer.end_object();
    Ok(writer.finish())
}

/// A `js` item: the code, and the values beside it.
fn js_json(code: &str, values: &[(&str, Given<'_>)]) -> Result<String, Refusal> {
    let mut writer = Writer::new(JsonPlace::Item(Shape::Js));
    writer.begin_object().expect("an object is one deep");
    writer.name("code");
    writer.string(code);
    writer.name("values");
    writer.begin_object().expect("two deep");
    for (name, value) in values {
        member_write(&mut writer, name, value)?;
    }
    writer.end_object();
    writer.end_object();
    Ok(writer.finish())
}

/// One name and its value. On a refusal the writer is left with a name
/// and no value, and the item is dropped with it.
fn member_write(writer: &mut Writer, name: &str, value: &Given<'_>) -> Result<(), Refusal> {
    writer.name(name);
    let written = match value {
        Given::Null => {
            writer.null();
            Ok(())
        }
        Given::Bool(value) => {
            writer.bool(*value);
            Ok(())
        }
        Given::Int(value) => {
            let whole = i64::try_from(*value).map_err(|_| {
                Refusal::threw(format!(
                    "{name:?} is {value}, past the whole numbers of 64 bits with a sign"
                ))
            })?;
            writer.i64(whole);
            Ok(())
        }
        Given::Float(value) => writer.f64(*value),
        Given::Text(value) => {
            writer.string(value);
            Ok(())
        }
        Given::Json(value) => writer.value(*value),
    };
    written.map_err(|error| match error {
        WriteError::Depth => Refusal::limit(format!(
            "{name:?} nests more than {JSON_DEPTH_MAX} deep, the item's own object counted \
             (json_depth_max)"
        )),
        WriteError::Float => Refusal::threw(format!("{name:?} is not a finite number")),
        WriteError::Surrogate => Refusal::threw(format!(
            "{name:?} holds a lone surrogate, which JSON a browser reads cannot carry"
        )),
    })
}

#[cfg(test)]
mod tests {
    use super::{Given, Page, Place};
    use crate::boundary::refused_at;
    use crate::db::refused;
    use crate::html::Html;
    use crate::id::Id;
    use crate::json::{self, Place as JsonPlace};
    use crate::protocol_generated::{FailureClass, ITEMS_MAX, ItemKind, PAGE_MAX, SELECTOR_MAX};

    /// The one item `write` writes.
    fn item(write: impl FnOnce(&mut Page)) -> (ItemKind, String) {
        let mut page = Page::new();
        write(&mut page);
        let mut items = page.into_items().unwrap();
        assert!(items.len() == 1);
        let item = items.remove(0);
        (item.kind, item.text)
    }

    #[test]
    fn each_place() {
        let places = [
            (Place::Ids, ItemKind::Html, "<p>a</p>"),
            (Place::Append("#l"), ItemKind::Append, "#l\n<p>a</p>"),
            (Place::Prepend("#l"), ItemKind::Prepend, "#l\n<p>a</p>"),
            (Place::Before("#l"), ItemKind::Before, "#l\n<p>a</p>"),
            (Place::After("#l"), ItemKind::After, "#l\n<p>a</p>"),
        ];
        for (place, kind, text) in places {
            let written = item(|page| page.html(Html::trusted("<p>a</p>"), place));
            assert!(written == (kind, text.to_owned()), "{place:?}");
        }
    }

    #[test]
    fn items_in_order() {
        let mut page = Page::new();
        page.html(Html::trusted("<p>a</p>"), Place::Ids);
        page.remove(".old");
        page.sig(&[("count", &3), ("ok", &true), ("label", &"<x>")]);
        page.run("f(n)", &[("n", &1), ("s", &"</b>")]);
        page.sig(&[]);
        page.run("g()", &[]);
        let items = page.into_items().unwrap();
        let written: Vec<(ItemKind, &str)> = items
            .iter()
            .map(|item| (item.kind, item.text.as_str()))
            .collect();
        let expected = [
            (ItemKind::Html, "<p>a</p>"),
            (ItemKind::Remove, ".old"),
            (
                ItemKind::Signals,
                "{\"count\":3,\"ok\":true,\"label\":\"\\u003cx>\"}",
            ),
            (
                ItemKind::Js,
                "{\"code\":\"f(n)\",\"values\":{\"n\":1,\"s\":\"\\u003c/b>\"}}",
            ),
            (ItemKind::Signals, "{}"),
            (ItemKind::Js, "{\"code\":\"g()\",\"values\":{}}"),
        ];
        assert!(written == expected);
    }

    #[test]
    fn each_value_given() {
        let id = Id::new(0xab).unwrap();
        let text = String::from("b");
        let document = json::read(b"[1, 2.50, {\"a\": null}]", JsonPlace::Data).unwrap();
        let scalars: [(Given<'_>, &str); 14] = [
            (true.into(), "true"),
            (i64::MIN.into(), "-9223372036854775808"),
            ((-4i32).into(), "-4"),
            (u32::MAX.into(), "4294967295"),
            (7usize.into(), "7"),
            (1.5.into(), "1.5"),
            (2.0.into(), "2.0"),
            ("a\"".into(), "\"a\\\"\""),
            ((&text).into(), "\"b\""),
            (text.clone().into(), "\"b\""),
            (id.into(), "\"000000000000000000000000000000ab\""),
            (Some("c").into(), "\"c\""),
            (Some(id).into(), "\"000000000000000000000000000000ab\""),
            (
                document.root().items().unwrap().nth(1).unwrap().into(),
                "2.50",
            ),
        ];
        for (value, json) in scalars {
            let (_, signals) = item(|page| page.sig(&[("v", &value)]));
            assert!(signals == format!("{{\"v\":{json}}}"), "{signals}");
            let (_, js) = item(|page| page.run("f", &[("v", &value)]));
            assert!(js == format!("{{\"code\":\"f\",\"values\":{{\"v\":{json}}}}}"));
        }
        // What `run` takes and no signal is.
        let others: [(Given<'_>, &str, &str); 3] = [
            (Given::Null, "null", "null"),
            (None::<i64>.into(), "null", "null"),
            (document.root().into(), "[1,2.50,{\"a\":null}]", "an array"),
        ];
        for (value, json, kind) in others {
            let (_, js) = item(|page| page.run("f", &[("v", &value)]));
            assert!(js == format!("{{\"code\":\"f\",\"values\":{{\"v\":{json}}}}}"));
            let refusal = refused(|| Page::new().sig(&[("a", &1), ("v", &value)]));
            assert!(refusal.class == FailureClass::Threw);
            assert!(
                refusal
                    .text
                    .starts_with(&format!("\"v\" is {kind}, which is no signal's value")),
                "{refusal}"
            );
        }
    }

    /// A value is lent as it stands: a literal, a field, a sum, an
    /// `Option`, a reference to any of them.
    #[test]
    fn values_are_lent() {
        let message = String::from("Added a.");
        let id = Id::new(0xab);
        let count = message.len();
        let (_, signals) = item(|page| {
            page.sig(&[
                ("name", &""),
                ("message", &message),
                ("again", &&message),
                ("count", &(count + 1)),
                ("small", &7u8),
                ("id", &id),
                ("ratio", &0.5),
            ]);
        });
        assert!(
            signals
                == "{\"name\":\"\",\"message\":\"Added a.\",\"again\":\"Added a.\",\
                    \"count\":9,\"small\":7,\
                    \"id\":\"000000000000000000000000000000ab\",\"ratio\":0.5}",
            "{signals}"
        );
        let (_, js) = item(|page| page.run("f(a, b)", &[("a", &None::<Id>), ("b", &7u64)]));
        assert!(
            js == "{\"code\":\"f(a, b)\",\"values\":{\"a\":null,\"b\":7}}",
            "{js}"
        );
        // An integer past an `i64` is refused where it is given.
        let refusal = refused(|| Page::new().run("f(b)", &[("b", &u64::MAX)]));
        assert!(refusal.text.starts_with("\"b\" is "), "{refusal}");
    }

    #[test]
    fn a_number_json_cannot_carry() {
        let large = usize::MAX;
        for value in [Given::from(large), f64::NAN.into(), f64::INFINITY.into()] {
            for refusal in [
                refused(|| Page::new().sig(&[("n", &value)])),
                refused(|| Page::new().run("f(n)", &[("n", &value)])),
            ] {
                assert!(refusal.class == FailureClass::Threw, "{refusal}");
                assert!(refusal.text.starts_with("\"n\" is "), "{refusal}");
            }
        }
        let most = usize::try_from(i64::MAX).unwrap();
        let (_, json) = item(|page| page.sig(&[("n", &most)]));
        assert!(json == "{\"n\":9223372036854775807}");
    }

    #[test]
    fn limits_refused_at_the_call() {
        let mut page = Page::new();
        for _ in 0..ITEMS_MAX {
            page.remove("#a");
        }
        let (refusal, line) = refused_at(|| page.remove("#a"));
        assert!(line == line!() - 1, "the developer's line");
        assert!(refusal.class == FailureClass::Limit && refusal.text.contains("items_max"));

        let mut page = Page::new();
        let most = Html::trusted("x".repeat(PAGE_MAX as usize));
        page.html(most, Place::Ids);
        let refusal = refused(|| page.html(Html::trusted("y"), Place::After("#a")));
        assert!(refusal.class == FailureClass::Limit && refusal.text.contains("page_max"));

        let mut page = Page::new();
        let selector = "s".repeat(SELECTOR_MAX);
        page.remove(&selector);
        let longer = format!("{selector}s");
        let placed = refused(|| page.html(Html::trusted("y"), Place::Before(&longer)));
        assert!(placed.class == FailureClass::Limit && placed.text.contains("selector_max"));
        assert!(refused(|| page.remove(&longer)).text == placed.text);
    }

    #[test]
    fn refused_at_the_call() {
        let threw = |call: &dyn Fn(&mut Page)| {
            let refusal = refused(|| call(&mut Page::new()));
            assert!(refusal.class == FailureClass::Threw, "{refusal}");
        };
        threw(&|page| page.remove(""));
        threw(&|page| page.remove("a\nb"));
        threw(&|page| page.html(Html::trusted("x"), Place::Append("")));
        threw(&|page| page.html(Html::trusted("a\u{7}b"), Place::Ids));
        item(|page| page.html(Html::trusted("a\tb\r\n"), Place::Ids));
        // A document is not placed, and is its page's only markup.
        let document = || Html::trusted("  <!DOCTYPE html><p>");
        threw(&|page| page.html(document(), Place::After("#a")));
        threw(&|page| {
            page.html(document(), Place::Ids);
            page.html(Html::trusted("<p>"), Place::Ids);
        });
        threw(&|page| {
            page.html(Html::trusted("<p>"), Place::Append("#a"));
            page.html(document(), Place::Ids);
        });
        // A page with nothing on it is no answer.
        let nothing = Page::new().into_items().unwrap_err();
        assert!(nothing.class == FailureClass::Threw);
        assert!(nothing.text == "the render wrote nothing on its page");
    }

    #[test]
    fn json_values_nest_to_the_limit() {
        let deep = |levels: usize| format!("{}{}", "[".repeat(levels), "]".repeat(levels));
        let fits = json::read(deep(14).as_bytes(), JsonPlace::Data).unwrap();
        let over = json::read(deep(15).as_bytes(), JsonPlace::Data).unwrap();
        item(|page| page.run("g()", &[("v", &fits.root())]));
        let refusal = refused(|| Page::new().run("g()", &[("v", &over.root())]));
        assert!(refusal.class == FailureClass::Limit);
        assert!(refusal.text.contains("json_depth_max"));
    }
}
