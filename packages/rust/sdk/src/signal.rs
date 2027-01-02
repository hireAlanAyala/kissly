//! A signal's first value the server gives, a part of an `html!` that
//! stands in the page's script (`"sig title = ", title, ";"`): the
//! encoder for a script. No action calls it. The build writes the call
//! round the value, in the copy of the file that is compiled
//! (`src/client_build.zig`), with the signal's name. It is TypeScript's
//! `signalValue` (`packages/ts/src/items.ts`) and Zig's `signal.value`
//! (`packages/zig/src/signal.zig`), and writes the same bytes.

use std::fmt::{self, Write as _};

use crate::db::refuse;
use crate::failure::Refusal;
use crate::id::Id;
use crate::json::{Place, Shape, Writer};

/// The largest whole number the browser's numbers hold with every one
/// below it, `Number.MAX_SAFE_INTEGER`: one past it would reach the
/// signal as another number.
const INT_MAX: i128 = (1 << 53) - 1;

/// What a signal holds, as a refusal says it.
const HOLDS: &str = "a signal holds a bool, a number, text or an id";

/// The JSON of a value, on one line and without a `<`, so that no text
/// in it ends the script: what `html!` takes inside a `<script>`, and
/// nowhere else.
#[derive(Clone, Debug)]
pub struct Encoded(String);

impl Encoded {
    pub(crate) fn as_str(&self) -> &str {
        &self.0
    }
}

/// For a page put together with `format!`.
impl fmt::Display for Encoded {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter.write_str(&self.0)
    }
}

/// What a signal's first value may be.
#[diagnostic::on_unimplemented(
    message = "a signal's first value cannot be a `{Self}`",
    note = "a signal holds a bool, a number (i32, i64, u32, u64, usize, f64), text (str, String) \
            or an Id"
)]
pub trait First {
    #[track_caller]
    fn encode(&self, name: &str) -> Encoded;
}

/// The first value of the signal `name`, encoded; one no signal holds
/// fails the render at this line, in the signal's name.
#[track_caller]
pub fn signal_value<T: First + ?Sized>(value: &T, name: &str) -> Encoded {
    value.encode(name)
}

impl First for bool {
    fn encode(&self, _: &str) -> Encoded {
        Encoded(self.to_string())
    }
}

macro_rules! whole {
    ($($Type:ty),*) => {$(
        impl First for $Type {
            #[track_caller]
            fn encode(&self, name: &str) -> Encoded {
                int(i128::try_from(*self).expect("at most 64 bits"), name)
            }
        }
    )*};
}

whole!(i32, i64, u32, u64, usize);

#[track_caller]
fn int(value: i128, name: &str) -> Encoded {
    if !(-INT_MAX..=INT_MAX).contains(&value) {
        refuse(Refusal::threw(format!(
            "sig {name}: its first value is {value}; the browser's numbers are exact from \
             -{INT_MAX} to {INT_MAX}: give it as text"
        )));
    }
    Encoded(value.to_string())
}

impl First for f64 {
    #[track_caller]
    fn encode(&self, name: &str) -> Encoded {
        if !self.is_finite() {
            refuse(Refusal::threw(format!(
                "sig {name}: its first value is {self}, which JSON has no way to say; {HOLDS}"
            )));
        }
        Encoded(float_text(*self))
    }
}

impl First for str {
    fn encode(&self, _: &str) -> Encoded {
        let mut writer = Writer::new(Place::Item(Shape::Any));
        writer.string(self);
        let text = writer.finish();
        assert!(!text.contains(['<', '\n', '\r', '\u{2028}', '\u{2029}']));
        Encoded(text)
    }
}

impl First for String {
    fn encode(&self, name: &str) -> Encoded {
        self.as_str().encode(name)
    }
}

impl First for Id {
    fn encode(&self, _: &str) -> Encoded {
        Encoded(format!("\"{self}\""))
    }
}

impl<T: First + ?Sized> First for &T {
    #[track_caller]
    fn encode(&self, name: &str) -> Encoded {
        (**self).encode(name)
    }
}

/// As in the other adapters, a value that may be missing is taken, and a
/// missing one refused.
impl<T: First> First for Option<T> {
    #[track_caller]
    fn encode(&self, name: &str) -> Encoded {
        let Some(value) = self else {
            refuse(Refusal::threw(format!(
                "sig {name}: its first value is null; {HOLDS}"
            )));
        };
        value.encode(name)
    }
}

/// A finite float as `Number.prototype.toString` writes it (ECMA-262,
/// "Number::toString"): the fewest digits that read back as the same
/// number, in full from 1e-6 up to 1e21, else with an exponent.
fn float_text(value: f64) -> String {
    assert!(value.is_finite());
    // Zero, and the zero below it: JSON has one.
    if value == 0.0 {
        return "0".to_owned();
    }
    // `d.ddde-dd`: the same fewest digits, in another form.
    let scientific = format!("{:e}", value.abs());
    let (mantissa, exponent) = scientific.split_once('e').expect("its form has an e");
    let digits = mantissa.replace('.', "");
    let exponent: i32 = exponent.parse().expect("a small whole number");
    assert!((1..=17).contains(&digits.len()));
    let mut text = String::new();
    if value < 0.0 {
        text.push('-');
    }
    // Where the point is: after this many digits.
    let point = exponent + 1;
    if !(-5..=21).contains(&point) {
        text.push_str(&digits[..1]);
        if digits.len() > 1 {
            text.push('.');
            text.push_str(&digits[1..]);
        }
        write!(text, "e{exponent:+}").expect("a String takes it");
        return text;
    }
    let Ok(whole) = usize::try_from(point) else {
        return text + "0." + &"0".repeat(point.unsigned_abs() as usize) + &digits;
    };
    if whole == 0 {
        text.push_str("0.");
        text.push_str(&digits);
    } else if digits.len() <= whole {
        text.push_str(&digits);
        text.push_str(&"0".repeat(whole - digits.len()));
    } else {
        text.push_str(&digits[..whole]);
        text.push('.');
        text.push_str(&digits[whole..]);
    }
    text
}

#[cfg(test)]
mod tests {
    use super::{Encoded, First, float_text, signal_value};
    use crate::db::refused;
    use crate::id::Id;

    fn written<T: First + ?Sized>(value: &T) -> String {
        signal_value(value, "name").to_string()
    }

    /// The values of the other adapters' tests
    /// (`packages/zig/test/signal_test.zig`, `packages/ts/test/items_test.ts`).
    #[test]
    fn a_first_value_is_its_json_and_ends_no_script() {
        assert!(written("</script>\"\u{2028}") == "\"\\u003c/script>\\\"\\u2028\"");
        assert!(written(&String::from("a</script>\"")) == "\"a\\u003c/script>\\\"\"");
        assert!(written("") == "\"\"");
        assert!(written(&3u32) == "3");
        assert!(written(&-7i64) == "-7");
        assert!(written(&true) == "true");
        assert!(written(&0.5) == "0.5");
        assert!(written(&-1.5) == "-1.5");
        let id = Id::new(0xa001).unwrap();
        assert!(written(&id) == "\"0000000000000000000000000000a001\"");
        assert!(written(&Some(id)) == written(&&id));
        assert!(written(&((1i64 << 53) - 1)) == "9007199254740991");
    }

    #[test]
    fn a_first_value_no_signal_holds_is_refused_in_its_name() {
        let refusal = |call: fn() -> Encoded| refused(|| drop(call())).text;
        let null = refusal(|| signal_value(&None::<Id>, "chosen"));
        assert!(
            null.starts_with("sig chosen: its first value is null"),
            "{null}"
        );
        let nan = refusal(|| signal_value(&f64::NAN, "part"));
        assert!(nan.starts_with("sig part: its first value is NaN"), "{nan}");
        let large = refusal(|| signal_value(&(1u64 << 53), "count"));
        assert!(
            large.starts_with("sig count: its first value is 9007199254740992"),
            "{large}"
        );
        let small = refusal(|| signal_value(&-(1i64 << 53), "count"));
        assert!(small.starts_with("sig count:"), "{small}");
    }

    /// The right side is what `String(value)` gives in node, as in
    /// `packages/zig/test/vectors_test.zig`.
    #[test]
    fn a_float_is_written_as_javascript_writes_it() {
        for (value, expected) in [
            (0.0, "0"),
            (-0.0, "0"),
            (1.0, "1"),
            (-2.5, "-2.5"),
            (0.1, "0.1"),
            (0.000_001, "0.000001"),
            (0.000_001_23, "0.00000123"),
            (0.000_000_1, "1e-7"),
            (1.5e-7, "1.5e-7"),
            (123_456_789_012_345_680_000.0, "123456789012345680000"),
            (1e21, "1e+21"),
            (1.25e21, "1.25e+21"),
            (1e20, "100000000000000000000"),
            (1234.5678, "1234.5678"),
            (1.797_693_134_862_315_7e308, "1.7976931348623157e+308"),
            (5e-324, "5e-324"),
            (-2.225_073_858_507_201_4e-308, "-2.2250738585072014e-308"),
            (
                -0.000_001_234_567_890_123_456_7,
                "-0.0000012345678901234567",
            ),
        ] {
            assert!(
                float_text(value) == expected,
                "{value:e}: {}",
                float_text(value)
            );
        }
    }
}
