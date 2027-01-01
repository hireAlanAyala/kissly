//! The SDK's values and routes against the server's vectors:
//! `param_vectors.json` (every value's bytes; every source of a one-trip
//! parameter, taken from the request as a handler's prefetch takes it;
//! every list as one JSON parameter; every cell read as a boolean), `method_vectors.json`,
//! `route_match_vectors.json`, `route_table_vectors.json` and
//! `query_param_vectors.json`.

mod json;

use json::{Json, vector};
use kissly::Id;
use kissly::Method;
use kissly::call;
use kissly::json::{Place, read};
use kissly::route::{Route, query_value, route_find, route_match};
use kissly::rows::{Cell, CellType};
use kissly::value::{ToValue, Value, list};

fn encoded(value: &Value<'_>) -> Vec<u8> {
    let mut out = Vec::new();
    value.encode(&mut out);
    assert!(out.len() == value.encoded_len());
    out
}

/// A vector's value: `null`, or one member naming its kind.
fn value_of(value: Json) -> Value<'static> {
    if value.value().is_null() {
        return Value::Null;
    }
    let (kind, given) = value.members().into_iter().next().expect("a kind");
    match kind.as_str() {
        "integer" => Value::Integer(given.str().parse().expect("an i64")),
        "float_bits" => Value::Float(f64::from_bits(
            u64::from_str_radix(given.str(), 16).expect("hex"),
        )),
        "text" => Value::Text(given.str().to_owned().into()),
        "blob" => Value::Blob(given.hex().into()),
        "boolean" => given.bool().to_value().into_owned(),
        other => panic!("a value of kind {other}"),
    }
}

#[test]
fn values() {
    let values = vector("param_vectors.json").get("values").items();
    assert!(values.len() == 18);
    for each in values {
        let value = value_of(each.get("value"));
        assert!(
            encoded(&value) == each.get("hex").hex(),
            "{}",
            each.get("name").str()
        );
        // Through `ToValue`, from the type a developer holds.
        let through = match &value {
            Value::Integer(integer) => encoded(&integer.to_value()),
            Value::Float(float) => encoded(&float.to_value()),
            Value::Text(text) => encoded(&text.as_ref().to_value()),
            Value::Blob(blob) => encoded(&blob.to_vec().to_value()),
            Value::Null => encoded(&None::<i64>.to_value()),
        };
        assert!(through == each.get("hex").hex());
    }
}

/// A cell read as a `bool` is 0 or 1, and any other is refused.
#[test]
fn booleans() {
    let cells = vector("param_vectors.json").get("booleans").items();
    assert!(cells.len() == 8);
    for each in cells {
        let name = each.get("name").str();
        let value = value_of(each.get("value"));
        // Of two refused ones, a wrong byte in one would not show below.
        assert!(encoded(&value) == each.get("hex").hex(), "{name}");
        let cell = match &value {
            Value::Null => Cell::Null,
            Value::Integer(integer) => Cell::Integer(*integer),
            Value::Float(float) => Cell::Float(*float),
            Value::Text(text) => Cell::Text(text.as_bytes()),
            Value::Blob(blob) => Cell::Blob(blob),
        };
        let read = bool::from_cell(cell).ok();
        assert!(read == each.get("boolean").value().bool(), "{name}");
    }
}

fn id(text: &str) -> Id {
    kissly::rows::id_parse(text.as_bytes()).expect("an id")
}

/// What a handler's prefetch gives for a source, from the request the
/// vectors name.
fn source_value(request: Json, source: Json) -> Value<'static> {
    let field = source.get("field").str();
    let absent = source.get("absent").str();
    let body = read(request.get("body").str().as_bytes(), Place::Body).unwrap();
    let target = format!(
        "{}?{}",
        request.get("path").str(),
        request.get("query").str()
    );
    let text = |value: Option<&str>| value.map(str::to_owned).to_value().into_owned();
    match source.get("source").str() {
        "id" => id(request.get("id").str()).to_value().into_owned(),
        "no_id" => None::<Id>.to_value().into_owned(),
        "path_param" => {
            let params = request.get("path_params");
            text(params.has(field).then(|| params.get(field).str()))
        }
        "body_field" => {
            let found = body.root().text(field);
            match absent {
                "null_value" => text(found),
                "empty" => text(Some(found.unwrap_or(""))),
                other => panic!("{other}"),
            }
        }
        "query_param" => {
            let found = query_value(&target, field);
            let fallback = source.get("value").get("text").str();
            match absent {
                "null_value" => found.to_value().into_owned(),
                "fallback" => {
                    assert!(found.is_none());
                    fallback.to_value().into_owned()
                }
                "fallback_or_empty" => {
                    assert!(found.as_deref() == Some(""));
                    fallback.to_value().into_owned()
                }
                other => panic!("{other}"),
            }
        }
        "literal_int" => (-7i64).to_value(),
        "now" => {
            // Milliseconds, whole, as the server gives a query.
            let now_us: i64 = request.get("now_us").str().parse().unwrap();
            Value::Integer(now_us / 1000)
        }
        "visitor" => id(request.get("visitor").str()).to_value().into_owned(),
        "user" => id(request.get("user").str()).to_value().into_owned(),
        "body_json_array" => {
            let items = body.root().get(field).unwrap().items().unwrap();
            let pids: Vec<&str> = items.map(|item| item.text("pid").unwrap()).collect();
            list(&pids).unwrap()
        }
        other => panic!("a source {other}"),
    }
}

#[test]
fn sources() {
    let vectors = vector("param_vectors.json");
    let request = vectors.get("request");
    let sources = vectors.get("sources").items();
    assert!(sources.len() == 15);
    for source in sources {
        let value = source_value(request, source);
        assert!(
            value == value_of(source.get("value")),
            "{}",
            source.get("name").str()
        );
        assert!(
            encoded(&value) == source.get("hex").hex(),
            "{}",
            source.get("name").str()
        );
    }
}

#[test]
fn lists() {
    let lists = vector("param_vectors.json").get("lists").items();
    assert!(lists.len() == 7);
    for each in lists {
        let text = each.get("json").str();
        assert!(encoded(&Value::Text(text.into())) == each.get("hex").hex());
        let document = read(text.as_bytes(), Place::Data).unwrap();
        let elements: Vec<_> = document.root().items().unwrap().collect();
        let types: Vec<&str> = each
            .get("json_each")
            .items()
            .iter()
            .map(|e| e.get("type").str())
            .collect();
        // What the SDK writes for the elements it can hold: the same
        // JSON, and of the same type to json_each.
        let values: Option<Vec<Value<'_>>> = elements
            .iter()
            .map(|element| match element.number() {
                Some(number) if number.is_integer() => number.i64().map(Value::Integer),
                Some(number) => Some(Value::Float(number.f64())),
                None => element.str().map(|text| Value::Text(text.into())),
            })
            .collect();
        let Some(values) = values else {
            // true, false, null, arrays and objects: no value of the SDK's
            // is one, but NULL.
            continue;
        };
        let Value::Text(written) = list(&values).unwrap() else {
            panic!("text")
        };
        let again = read(written.as_bytes(), Place::Data).unwrap();
        assert!(again.root().items().unwrap().count() == types.len());
        for (element, kind) in again.root().items().unwrap().zip(&types) {
            let found = match element.number() {
                Some(number) if number.is_integer() => "integer",
                Some(_) => "real",
                None => "text",
            };
            assert!(found == *kind, "{}", each.get("name").str());
        }
        match each.get("name").str() {
            // `1e3` is written `1000.0`, the shortest that reads back and
            // is no integer: a real all the same (above).
            "floats, and an integer written with an exponent" => {}
            // `\u00e9` is written as the character: the same text.
            "text with escapes" => assert!(again.root() == document.root()),
            name => assert!(written == text, "{name}"),
        }
    }
}

#[test]
fn methods() {
    let methods = vector("method_vectors.json").get("methods").items();
    assert!(methods.len() == Method::ALL.len());
    for (index, (name, method)) in methods.iter().zip(Method::ALL).enumerate() {
        assert!(method.name() == name.str());
        assert!(method as usize == index);
        assert!(Method::from_value(u8::try_from(index).unwrap()) == Some(method));
    }
    assert!(Method::from_value(4).is_none());
}

#[test]
fn route_matches() {
    let vectors = vector("route_match_vectors.json");
    for each in vectors.get("match").items() {
        let pattern: &'static str = each.get("pattern").str();
        let params = route_match(each.get("path").str(), pattern).expect("a match");
        let expected = each.get("params").members();
        assert!(params.len() == expected.len());
        for ((name, value), (key, given)) in params.iter().zip(&expected) {
            assert!(name == key);
            assert!(value == given.str());
        }
    }
    for each in vectors.get("no_match").items() {
        let pattern: &'static str = each.get("pattern").str();
        assert!(
            route_match(each.get("path").str(), pattern).is_none(),
            "{}",
            each.get("_reason").str()
        );
    }
}

#[test]
fn a_request_has_one_route() {
    let vectors = vector("route_table_vectors.json");
    let method = |each: &Json| {
        let name = each.get("method");
        *Method::ALL.iter().find(|m| m.name() == name.str()).unwrap()
    };
    let named = vectors.get("routes").items();
    let route = |each: &Json| Route {
        method: method(each),
        pattern: each.get("pattern").str(),
        query: &[],
    };
    let routes: Vec<Route> = named.iter().map(route).collect();
    let requests = vectors.get("requests").items();
    assert!(!routes.is_empty() && !requests.is_empty());
    for each in requests {
        let found = route_find(&routes, method(&each), each.get("target").str());
        let action = found.map(|index| named[index].get("action").str());
        let expected = each.get("action");
        let expected = (!expected.value().is_null()).then(|| expected.str());
        assert!(action == expected, "{}", each.get("target").str());
    }
}

/// A route_prefetch CALL of `target`'s bytes.
fn route_prefetch_frame(target: &[u8]) -> Vec<u8> {
    let mut frame = vec![16, 0, 0, 0, 0, 0, 0, 0, 1, 0, 14];
    frame.extend_from_slice(b"route_prefetch");
    frame.extend_from_slice(&1u64.to_be_bytes()); // now
    frame.extend_from_slice(&1u128.to_le_bytes()); // a visitor
    frame.extend_from_slice(&[0; 16]);
    frame.extend_from_slice(&[7; 32]);
    frame.extend_from_slice(&[0; 20]);
    frame.push(Method::Get as u8);
    frame.extend_from_slice(&u16::try_from(target.len()).unwrap().to_be_bytes());
    frame.extend_from_slice(target);
    frame.extend_from_slice(&[0, 0]);
    frame
}

#[test]
fn query_params() {
    let vectors = vector("query_param_vectors.json").get("vectors").items();
    assert!(vectors.len() == 1_088);
    let route = Route {
        method: Method::Get,
        pattern: "/p",
        query: &["q", "x"],
    };
    let mut ascii = 0;
    for each in vectors {
        let mut target = b"/p?".to_vec();
        target.extend_from_slice(&each.get("query").hex());
        let name = each.get("name").str();
        let expected = (!each.get("value").value().is_null())
            .then(|| String::from_utf8(each.get("value").hex()).expect("UTF-8"));
        // The vectors' reader makes text of the bytes first, as here.
        assert!(
            query_value(&String::from_utf8_lossy(&target), name) == expected,
            "{}",
            each.get("query").str()
        );
        let frame = route_prefetch_frame(&target);
        if !each.get("ascii").bool() {
            // The server refuses such a target before a CALL is made;
            // a CALL with one is not read.
            let refused = call::call_read(&frame).unwrap_err();
            assert!(
                refused.refusal.class == kissly::protocol_generated::FailureClass::CallUnreadable
            );
            continue;
        }
        ascii += 1;
        let (_, call) = call::call_read(&frame).expect("an ASCII target");
        let call::Call::RoutePrefetch(call) = call else {
            panic!("route_prefetch")
        };
        assert!(call.target.as_bytes() == target);
        if name == "q" || name == "x" {
            let request = route.request(call.method, call.target, call.body).unwrap();
            assert!(request.param(name) == expected.as_deref());
        }
    }
    assert!(ascii == 893);
}
