//! Why a CALL failed, as its answer says it (protocol 28): a class, a
//! place in the project's source (empty when there is none to give) and
//! a text, `[class: u8][place_len: u16 BE][place][text_len: u16 BE]
//! [text]` after the failure flag. `limit` is the SDK's
//! refusal of a limit of the wire's at the call that met it, its text
//! naming the constant; `call_unreadable` is a CALL the SDK could not
//! read, before any handler ran; `threw` is anything else of the
//! handler's (`assertion` is the SDK's `assert!` alone, which the
//! failure boundary tells apart, not this module).

use std::fmt;

use crate::protocol_generated::FailureClass;

/// A failure: its class, its text for the server's log, and where in the
/// project's source it happened (`src/todos.rs:12`), or nothing.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Refusal {
    pub class: FailureClass,
    pub text: String,
    pub place: String,
}

impl Refusal {
    /// A limit of the wire's, met at a call. `text` names the constant.
    pub fn limit(text: impl Into<String>) -> Refusal {
        Refusal {
            class: FailureClass::Limit,
            text: text.into(),
            place: String::new(),
        }
    }

    /// A CALL this SDK could not read: no handler ran.
    pub fn unreadable(text: impl Into<String>) -> Refusal {
        Refusal {
            class: FailureClass::CallUnreadable,
            text: text.into(),
            place: String::new(),
        }
    }

    /// The handler's own mistake, which no limit names: a value SQL
    /// cannot be given, markup that cannot be sent.
    pub fn threw(text: impl Into<String>) -> Refusal {
        Refusal {
            class: FailureClass::Threw,
            text: text.into(),
            place: String::new(),
        }
    }

    /// The same refusal, its text after `prefix` and a colon: the phase
    /// and action that met it (`[handle] .add_todo`).
    pub fn within(self, prefix: &str) -> Refusal {
        Refusal {
            class: self.class,
            text: format!("{prefix}: {}", self.text),
            place: self.place,
        }
    }
}

impl fmt::Display for Refusal {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(formatter, "{}", self.text)?;
        if !self.place.is_empty() {
            write!(formatter, " (at {})", self.place)?;
        }
        write!(formatter, " ({})", self.class.name())
    }
}

/// `text` in at most `max` bytes, cut on a character: no UTF-8 sequence
/// is left half.
pub fn text_cut(text: &str, max: usize) -> &str {
    if text.len() <= max {
        return text;
    }
    let mut end = max;
    // A character is at most 4 bytes: the loop runs at most 3 times.
    while !text.is_char_boundary(end) {
        end -= 1;
    }
    assert!(end <= max);
    assert!(max - end < 4);
    &text[..end]
}

/// `place` in at most `max` bytes, its end kept: the file's name and its
/// line are there, and a long path loses its first folders.
pub fn place_cut(place: &str, max: usize) -> &str {
    if place.len() <= max {
        return place;
    }
    let mut start = place.len() - max;
    // A character is at most 4 bytes: the loop runs at most 3 times.
    while !place.is_char_boundary(start) {
        start += 1;
    }
    assert!(place.len() - start <= max);
    &place[start..]
}

#[cfg(test)]
mod tests {
    use super::{Refusal, place_cut, text_cut};
    use crate::protocol_generated::FailureClass;

    #[test]
    fn cut_on_a_character() {
        assert!(text_cut("abc", 3) == "abc");
        assert!(text_cut("abc", 2) == "ab");
        // é is 2 bytes, 😀 4.
        assert!(text_cut("aé", 2) == "a");
        assert!(text_cut("aé", 3) == "aé");
        assert!(text_cut("😀", 3).is_empty());
        assert!(text_cut("x😀", 4) == "x");
        assert!(text_cut("", 0).is_empty());
    }

    #[test]
    fn a_place_keeps_its_end() {
        assert!(place_cut("src/a.rs:1", 10) == "src/a.rs:1");
        assert!(place_cut("src/a.rs:1", 6) == "a.rs:1");
        assert!(place_cut("é:1", 3) == ":1");
        let mut refusal = Refusal::threw("t");
        assert!(refusal.to_string() == "t (threw)");
        refusal.place = "src/a.rs:1".to_owned();
        assert!(refusal.within("p").to_string() == "p: t (at src/a.rs:1) (threw)");
    }

    #[test]
    fn classes() {
        assert!(Refusal::limit("l").class == FailureClass::Limit);
        assert!(Refusal::threw("t").class == FailureClass::Threw);
        assert!(Refusal::unreadable("u").class == FailureClass::CallUnreadable);
        let within = Refusal::limit("more than writes_max").within("[handle] .a");
        assert!(within.text == "[handle] .a: more than writes_max");
        assert!(within.class == FailureClass::Limit);
    }
}
