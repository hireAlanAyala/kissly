//! A request as a `route` is given it: its method, its target, its body
//! and its parameters, the pattern's (`/products/:id`) and the query's
//! the route names (`// query q`).
//!
//! The pattern is matched as the server's `match_route` matches it
//! (`parse.zig`, `route_match_vectors.json`): segments split on `/`,
//! the query string left out, a literal segment equal, a `:name` one not
//! empty, and as many segments as the pattern has. A path parameter is
//! the segment as sent, not decoded. A query parameter is the first
//! value of its name, as `URLSearchParams` reads it after the target's
//! first `?` (`query_param_vectors.json`): `+` is a space, a `%` and two
//! hex digits a byte, any other `%` itself, and bytes that are not UTF-8
//! U+FFFD each where `TextDecoder` puts one.

use std::borrow::Cow;

use crate::call::Method;
use crate::id::Id;
use crate::json::{self, Document, Place, ReadError, Value};

/// The most `:name` segments of a pattern (`max_route_params` in
/// `parse.zig`).
pub const ROUTE_PARAMS_MAX: usize = 4;

/// One route of the table the build writes: a `// match` line and the
/// query parameters the route names.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Route {
    pub method: Method,
    pub pattern: &'static str,
    pub query: &'static [&'static str],
}

impl Route {
    /// The request as this route's `route` is given it, or none when the
    /// method or the pattern does not match.
    pub fn request<'a>(
        &self,
        method: Method,
        target: &'a str,
        body: &'a str,
    ) -> Option<Request<'a>> {
        assert!(self.pattern.starts_with('/'));
        if method != self.method {
            return None;
        }
        let mut params = route_match(target, self.pattern)?;
        for name in self.query {
            if let Some(value) = query_value(target, name) {
                params.push((name, Cow::Owned(value)));
            }
        }
        Some(Request {
            method,
            target,
            body,
            params,
        })
    }
}

/// The path parameters of `target` under `pattern`, by name, or none
/// when it does not match.
pub fn route_match<'a>(
    target: &'a str,
    pattern: &'static str,
) -> Option<Vec<(&'static str, Cow<'a, str>)>> {
    assert!(pattern.starts_with('/'));
    if !target.starts_with('/') {
        return None;
    }
    let path = target.split_once('?').map_or(target, |(path, _)| path);
    let mut params = Vec::new();
    if pattern == "/" {
        return (path == "/").then_some(params);
    }
    let mut segments = path[1..].split('/');
    for literal in pattern[1..].split('/') {
        let segment = segments.next()?;
        if let Some(name) = literal.strip_prefix(':') {
            if segment.is_empty() {
                return None;
            }
            assert!(params.len() < ROUTE_PARAMS_MAX);
            params.push((name, Cow::Borrowed(segment)));
        } else if segment != literal {
            return None;
        }
    }
    segments.next().is_none().then_some(params)
}

/// The place in `routes`, in the order the build writes them, of the one
/// route a request is for, or none: the first whose method and pattern
/// match, and whose `:id` is an id. The build puts the winner of two
/// that match one address first, and refuses two of which neither wins
/// (`route_table.zig`, `route_table_vectors.json`). Its `route` may
/// still refuse the request; no other route is then tried.
pub fn route_find<'r>(
    routes: impl IntoIterator<Item = &'r Route>,
    method: Method,
    target: &str,
) -> Option<usize> {
    routes.into_iter().position(|route| {
        route.method == method
            && route_match(target, route.pattern).is_some_and(|params| {
                let id = params.iter().find(|(name, _)| *name == "id");
                id.is_none_or(|(_, text)| id_read(text).is_some())
            })
    })
}

/// An id from its text, a path's `:id` or what a route gave, as the
/// server reads it (`id_parse`, `parse.zig`): 32 lowercase hex digits
/// once its dashes are removed, not all zero. None for anything else:
/// nothing is padded, cut or read as another id.
pub(crate) fn id_read(text: &str) -> Option<Id> {
    let mut number: u128 = 0;
    let mut digits = 0;
    for byte in text.bytes().filter(|byte| *byte != b'-') {
        let digit = match byte {
            b'0'..=b'9' => byte - b'0',
            b'a'..=b'f' => byte - b'a' + 10,
            _ => return None,
        };
        if digits == 32 {
            return None;
        }
        number = number << 4 | u128::from(digit);
        digits += 1;
    }
    if digits < 32 {
        return None;
    }
    Id::new(number)
}

/// The first value of the query parameter `name` in `target`, decoded,
/// or none when the query has no such name.
pub fn query_value(target: &str, name: &str) -> Option<String> {
    let (_, query) = target.split_once('?')?;
    // `URLSearchParams` takes a leading `?` off what it is given.
    let query = query.strip_prefix('?').unwrap_or(query);
    for pair in query.split('&').filter(|pair| !pair.is_empty()) {
        let (key, value) = pair.split_once('=').unwrap_or((pair, ""));
        if form_decode(key) == name {
            return Some(form_decode(value));
        }
    }
    None
}

/// `application/x-www-form-urlencoded`'s decoding of one name or value.
fn form_decode(text: &str) -> String {
    let bytes = text.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut at = 0;
    while at < bytes.len() {
        let byte = bytes[at];
        if byte == b'%' && at + 3 <= bytes.len() {
            let digit = |byte: u8| char::from(byte).to_digit(16);
            if let (Some(high), Some(low)) = (digit(bytes[at + 1]), digit(bytes[at + 2])) {
                out.push(u8::try_from(high * 16 + low).expect("two hex digits"));
                at += 3;
                continue;
            }
        }
        out.push(if byte == b'+' { b' ' } else { byte });
        at += 1;
    }
    String::from_utf8_lossy(&out).into_owned()
}

/// What a `route` is given.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Request<'a> {
    method: Method,
    target: &'a str,
    body: &'a str,
    params: Vec<(&'static str, Cow<'a, str>)>,
}

impl<'a> Request<'a> {
    pub fn method(&self) -> Method {
        self.method
    }

    /// The request target: its path, and its query string after `?`.
    pub fn target(&self) -> &'a str {
        self.target
    }

    /// The target's path, without its query string.
    pub fn path(&self) -> &'a str {
        self.target
            .split_once('?')
            .map_or(self.target, |(path, _)| path)
    }

    /// The body as it was sent: UTF-8, a leading byte order mark kept.
    pub fn body(&self) -> &'a str {
        self.body
    }

    /// A path parameter of the route's pattern, or a query parameter it
    /// names, by name; none when the query does not have it.
    pub fn param(&self, name: &str) -> Option<&str> {
        let found = self.params.iter().find(|(key, _)| *key == name);
        found.map(|(_, value)| value.as_ref())
    }

    /// The body read as JSON, as `JSON.parse` reads it, nested at most
    /// `JSON_DEPTH_MAX` deep; none when it is not.
    pub fn json(&self) -> Option<Body> {
        self.json_read().ok()
    }

    /// The body read as JSON, or why it is not.
    pub fn json_read(&self) -> Result<Body, ReadError> {
        json::read(self.body.as_bytes(), Place::Body).map(Body)
    }
}

/// A request's body, read as JSON.
#[derive(Clone, Debug)]
pub struct Body(Document);

impl Body {
    /// Its one value.
    pub fn value(&self) -> Value<'_> {
        self.0.root()
    }

    /// The member `name` of the object it is (the last of a repeated
    /// name, as `JSON.parse` takes it).
    pub fn get(&self, name: &str) -> Option<Value<'_>> {
        self.value().get(name)
    }

    /// The text of its member `name`, when that is a string.
    pub fn text(&self, name: &str) -> Option<&str> {
        self.value().text(name)
    }
}

#[cfg(test)]
mod tests {
    use super::{Id, Method, Route, id_read, query_value, route_match};

    #[test]
    fn ids_read() {
        let digits = "0123456789abcdef0011223344556677";
        let id = Id::new(0x0123_4567_89ab_cdef_0011_2233_4455_6677);
        assert!(id_read(digits) == id);
        assert!(id_read("01234567-89ab-cdef-0011-223344556677") == id);
        assert!(id_read(&format!("-{digits}--")) == id);
        let zeros = "0".repeat(32);
        let longer = format!("{digits}0");
        let padded = format!("0{digits}");
        for text in [
            "",
            "-",
            "1",
            zeros.as_str(),
            &digits[1..],
            &longer,
            &padded,
            &digits.to_uppercase(),
            &digits.replace('f', "g"),
            &digits.replacen('0', "+", 1),
            &format!(" {digits}"),
        ] {
            assert!(id_read(text).is_none(), "{text}");
        }
    }

    #[test]
    fn a_route_takes_its_query_names() {
        let route = Route {
            method: Method::Get,
            pattern: "/products/:id",
            query: &["tab", "none"],
        };
        let request = route
            .request(Method::Get, "/products/a1?tab=s%74ock+x", "")
            .unwrap();
        assert!(request.param("id") == Some("a1"));
        assert!(request.param("tab") == Some("stock x"));
        assert!(request.param("none").is_none());
        assert!(request.path() == "/products/a1");
        assert!(route.request(Method::Post, "/products/a1", "").is_none());
        assert!(route.request(Method::Get, "/products/", "").is_none());
    }

    #[test]
    fn json_bodies() {
        let route = Route {
            method: Method::Post,
            pattern: "/todos",
            query: &[],
        };
        let request = route
            .request(Method::Post, "/todos", "{\"title\":\"a\"}")
            .unwrap();
        assert!(request.json().unwrap().text("title") == Some("a"));
        let request = route.request(Method::Post, "/todos", "\u{feff}{}").unwrap();
        assert!(request.json().is_none()); // A byte order mark is no JSON.
        let deep = format!("{}{}", "[".repeat(17), "]".repeat(17));
        assert!(
            route
                .request(Method::Post, "/todos", &deep)
                .unwrap()
                .json()
                .is_none()
        );
    }

    #[test]
    fn query_values() {
        assert!(query_value("/p", "q").is_none());
        assert!(query_value("/p?", "q").is_none());
        assert!(query_value("/p?q", "q").as_deref() == Some(""));
        assert!(query_value("/p??q=lead", "q").as_deref() == Some("lead"));
        assert!(query_value("/p?q=%zz%4", "q").as_deref() == Some("%zz%4"));
        assert!(query_value("/p?%71=e&q=2", "q").as_deref() == Some("e"));
        assert!(query_value("/p?q=%ff", "q").as_deref() == Some("\u{fffd}"));
        assert!(query_value("/p?q=a#b", "q").as_deref() == Some("a#b"));
        assert!(route_match("/a/b?x=/c", "/a/:n").unwrap()[0].1 == "b");
    }
}
