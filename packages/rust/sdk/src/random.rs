//! The randomness a handler is given (`ctx.random`): values drawn by name
//! from the operation's seed, which every CALL of the operation carries.
//! The derivation is the server's (`src/dte/handler_random.zig`,
//! `docs/internal/decision-handler-random.md`), the TypeScript SDK's
//! (`packages/ts/src/random.ts`) and this; all three pass
//! `packages/vectors/random_vectors.json`.
//!
//! ```text
//! block(kind, name, counter) = HMAC-SHA256(key = seed,
//!     message = [kind] ++ u16_be(len(name)) ++ name ++ u32_be(counter))
//!
//! id(name)        kind 1: the first 16 bytes of block(1, name, 0), as a
//!                 number most significant first (counter 1, 2, 3 while
//!                 they are all zero)
//! bytes(name, n)  kind 2: the first n bytes of block(2, name, 0) ++ ...
//! int(name, n)    kind 3: the first 8 bytes of block(3, name, 0),
//!                 big-endian, mod n
//! ```
//!
//! The same draw gives the same value in every phase of one operation,
//! and every run of it. A phase is given its own `Draws`, made by the
//! SDK from the CALL's seed, which holds the rules of one phase
//! (`syntax-audit.md`, piece 8.3; design 2.6): at most `DRAWS_MAX`
//! draws, and a name drawn once, so that a copy-pasted draw does not
//! silently give two things one value (a loop builds its names,
//! `format!("line_{i}")`). Each rule, and each limit of a name, a bound
//! and a count of bytes, is refused at the draw, as a failure of class `limit` at the
//! developer's line. These two rules are the adapter's alone: the
//! server does not see a draw. (The TypeScript SDK owes them: its
//! `random` keeps no state.) `Random` is the math underneath, the
//! crate's own.

use std::cell::RefCell;

use crate::db::refuse;
use crate::failure::Refusal;
use crate::id::Id;
use crate::protocol_generated::{
    RANDOM_BYTES_MAX, RANDOM_ID_COUNTERS_MAX, RANDOM_INT_BOUND_MAX, RANDOM_NAME_MAX,
    RANDOM_SEED_SIZE, RandomKind,
};
use crate::sha256::{DIGEST_SIZE, HmacSha256};

/// The most draws one phase makes: piece 8.3's, the adapter's alone (no
/// constant of the server's names it yet; when `primitives.json` does,
/// the generated one replaces this).
pub const DRAWS_MAX: usize = 64;

/// A phase's randomness (`ctx.random`): drawn by name, each name once,
/// at most `DRAWS_MAX` draws. Only the SDK makes one, from the CALL's
/// seed, and each phase is given its own: it is neither `Copy` nor
/// `Clone`.
///
/// ```
/// # use kissly::prelude::*;
/// # pub struct Prefetched {}
/// pub fn handle(ctx: &HandleCtx<NoData, Prefetched>, db: &mut WriteDb) {
///     let token = ctx.random.bytes("token", 16);
///     let die = ctx.random.int("die", 6);
///     db.execute(
///         "INSERT INTO games (id, token, die) VALUES (?1, ?2, ?3)",
///         params![ctx.random.id("game"), token, die],
///         Written::default(),
///     );
/// }
/// ```
pub struct Draws {
    random: Random,
    /// The names drawn in this phase, in order.
    drawn: RefCell<Vec<String>>,
}

impl Draws {
    pub(crate) fn new(seed: [u8; RANDOM_SEED_SIZE]) -> Draws {
        Draws {
            random: Random::from_seed(seed),
            drawn: RefCell::new(Vec::new()),
        }
    }

    /// The seed, for the next phase's own `Draws`.
    pub(crate) fn seed(&self) -> [u8; RANDOM_SEED_SIZE] {
        self.random.seed
    }

    /// An id, never zero, drawn by `name`.
    #[track_caller]
    pub fn id(&self, name: &str) -> Id {
        self.draw("id", name);
        self.random.id(name)
    }

    /// An integer from 0 to `n` - 1, drawn by `name`: `n` is 1 to 2^32.
    #[track_caller]
    pub fn int(&self, name: &str, n: u64) -> u32 {
        if n == 0 || n > RANDOM_INT_BOUND_MAX {
            refuse(Refusal::limit(format!(
                "random.int({name:?}, {n}): n is 1 to 2^32 ({RANDOM_INT_BOUND_MAX}, \
                 random_int_bound_max)"
            )));
        }
        self.draw("int", name);
        self.random.int(name, n)
    }

    /// `n` bytes drawn by `name`: `n` is 1 to 256.
    #[track_caller]
    pub fn bytes(&self, name: &str, n: usize) -> Vec<u8> {
        if n == 0 || n > RANDOM_BYTES_MAX {
            refuse(Refusal::limit(format!(
                "random.bytes({name:?}, {n}): n is 1 to {RANDOM_BYTES_MAX} (random_bytes_max)"
            )));
        }
        self.draw("bytes", name);
        self.random.bytes(name, n)
    }

    /// Counts a draw of `name`, refusing it past a rule of the phase's.
    #[track_caller]
    fn draw(&self, draw: &str, name: &str) {
        if name.is_empty() || name.len() > RANDOM_NAME_MAX {
            refuse(Refusal::limit(format!(
                "random.{draw}: a name is 1 to {RANDOM_NAME_MAX} bytes of UTF-8 \
                 (random_name_max), not {}",
                name.len()
            )));
        }
        let mut drawn = self.drawn.borrow_mut();
        assert!(drawn.len() <= DRAWS_MAX);
        if drawn.iter().any(|before| before == name) {
            refuse(Refusal::limit(format!(
                "random.{draw}({name:?}): a phase draws a name once, and {name:?} is drawn \
                 already; two draws of one name give one value (a loop builds its names: \
                 format!(\"line_{{i}}\"))"
            )));
        }
        if drawn.len() == DRAWS_MAX {
            refuse(Refusal::limit(format!(
                "random.{draw}({name:?}): a phase draws at most {DRAWS_MAX} values \
                 (random_draws_max); this would be {}",
                DRAWS_MAX + 1
            )));
        }
        drawn.push(name.to_owned());
    }
}

/// An operation's randomness: its seed, and nothing else. The math under
/// `Draws`, which keeps no state; the crate's own.
#[derive(Clone, Copy, Debug)]
pub(crate) struct Random {
    seed: [u8; RANDOM_SEED_SIZE],
}

impl Random {
    /// The randomness of a CALL, from the seed it carries.
    pub(crate) const fn from_seed(seed: [u8; RANDOM_SEED_SIZE]) -> Random {
        Random { seed }
    }

    /// An id, never zero, drawn by `name`.
    #[track_caller]
    pub(crate) fn id(&self, name: &str) -> Id {
        name_check("id", name);
        let mut counter: u32 = 0;
        loop {
            assert!((counter as usize) < RANDOM_ID_COUNTERS_MAX);
            let block = self.block(RandomKind::Id, name, counter);
            let mut first = [0u8; 16];
            first.copy_from_slice(&block[..16]);
            if let Some(id) = Id::new(u128::from_be_bytes(first)) {
                return id;
            }
            counter += 1;
        }
    }

    /// An integer from 0 to `n` - 1, drawn by `name`: `n` is 1 to 2^32.
    ///
    /// 64 bits mod `n`, with no rejection loop: the bias is below
    /// n / 2^64, at most 2^-32 (`handler_random.zig`, `int`).
    #[track_caller]
    pub(crate) fn int(&self, name: &str, n: u64) -> u32 {
        name_check("int", name);
        if n == 0 || n > RANDOM_INT_BOUND_MAX {
            panic!(
                "random.int: n is 1 to 2^32 ({RANDOM_INT_BOUND_MAX}, random_int_bound_max), \
                 not {n}"
            );
        }
        let block = self.block(RandomKind::Int, name, 0);
        let mut first = [0u8; 8];
        first.copy_from_slice(&block[..8]);
        let value = u32::try_from(u64::from_be_bytes(first) % n).expect("below 2^32");
        assert!(u64::from(value) < n);
        value
    }

    /// `n` bytes drawn by `name`: `n` is 1 to 256. A shorter draw is the
    /// start of a longer one by the same name.
    #[track_caller]
    pub(crate) fn bytes(&self, name: &str, n: usize) -> Vec<u8> {
        // Refused at `Draws::bytes`, the one caller outside the tests.
        assert!((1..=RANDOM_BYTES_MAX).contains(&n));
        name_check("bytes", name);
        let mut out = vec![0u8; n];
        let mut filled = 0;
        let mut counter: u32 = 0;
        while filled < n {
            assert!((counter as usize) < RANDOM_BYTES_MAX / DIGEST_SIZE);
            let block = self.block(RandomKind::Bytes, name, counter);
            let take = DIGEST_SIZE.min(n - filled);
            out[filled..filled + take].copy_from_slice(&block[..take]);
            filled += take;
            counter += 1;
        }
        assert!(filled == n);
        out
    }

    fn block(&self, kind: RandomKind, name: &str, counter: u32) -> [u8; DIGEST_SIZE] {
        assert!(!name.is_empty() && name.len() <= RANDOM_NAME_MAX);
        let length = u16::try_from(name.len()).expect("RANDOM_NAME_MAX fits in a u16");
        HmacSha256::new(&self.seed)
            .update(&[kind as u8])
            .update(&length.to_be_bytes())
            .update(name.as_bytes())
            .update(&counter.to_be_bytes())
            .finish()
    }
}

/// A name is 1 to `RANDOM_NAME_MAX` bytes of UTF-8 (a `&str` is UTF-8).
#[track_caller]
fn name_check(draw: &str, name: &str) {
    if name.is_empty() || name.len() > RANDOM_NAME_MAX {
        panic!(
            "random.{draw}: a name is 1 to {RANDOM_NAME_MAX} bytes of UTF-8 \
             (random_name_max), not {}",
            name.len()
        );
    }
}

#[cfg(test)]
mod tests {
    use super::{DRAWS_MAX, Draws, Random};
    use crate::db::refused;
    use crate::json::{self, Place, Value};
    use crate::protocol_generated::{
        self as protocol, FailureClass, RANDOM_BYTES_MAX, RANDOM_INT_BOUND_MAX, RANDOM_NAME_MAX,
    };
    use crate::sha256;

    const SEED: [u8; 32] = [0x5a; 32];

    #[test]
    fn the_same_draw_the_same_value() {
        let random = Random::from_seed(SEED);
        assert!(random.id("order") == random.id("order"));
        assert!(random.int("die", 6) == random.int("die", 6));
        assert!(random.bytes("token", 32) == random.bytes("token", 32));
        assert!(random.id("a") != random.id("b"));
        assert!(random.id("x").get().to_be_bytes()[..] != random.bytes("x", 16));
        let other = Random::from_seed([0x5b; 32]);
        assert!(other.id("order") != random.id("order"));
    }

    #[test]
    fn names_at_their_limits() {
        let random = Random::from_seed(SEED);
        random.id("x");
        random.id(&"n".repeat(RANDOM_NAME_MAX));
        // 32 characters of two bytes each: 64 bytes.
        random.id(&"é".repeat(32));
        assert!(random.int("x", 1) == 0);
        random.int("x", RANDOM_INT_BOUND_MAX);
        assert!(random.bytes("x", 1).len() == 1);
        assert!(random.bytes("x", 256).len() == 256);
    }

    #[test]
    #[should_panic(
        expected = "random.id: a name is 1 to 64 bytes of UTF-8 (random_name_max), not 0"
    )]
    fn an_empty_name() {
        Random::from_seed(SEED).id("");
    }

    #[test]
    #[should_panic(expected = "(random_name_max), not 65")]
    fn a_name_of_65_bytes() {
        Random::from_seed(SEED).id(&"n".repeat(65));
    }

    #[test]
    #[should_panic(expected = "(random_name_max), not 66")]
    fn a_name_of_33_characters_and_66_bytes() {
        Random::from_seed(SEED).bytes(&"é".repeat(33), 4);
    }

    #[test]
    #[should_panic(
        expected = "random.int: n is 1 to 2^32 (4294967296, random_int_bound_max), not 0"
    )]
    fn int_with_n_0() {
        Random::from_seed(SEED).int("x", 0);
    }

    #[test]
    #[should_panic(expected = "random_int_bound_max), not 4294967297")]
    fn int_with_n_past_2_to_the_32() {
        Random::from_seed(SEED).int("x", RANDOM_INT_BOUND_MAX + 1);
    }

    #[test]
    fn a_shorter_draw_starts_a_longer_one() {
        let random = Random::from_seed(SEED);
        let token = random.bytes("token", 16);
        let longer = random.bytes("token", 32);
        assert!(token[..] == longer[..16]);
    }

    #[test]
    fn a_phase_draws_a_name_once() {
        let draws = Draws::new(SEED);
        let random = Random::from_seed(SEED);
        assert!(draws.id("order") == random.id("order"));
        assert!(draws.int("die", 6) == random.int("die", 6));
        assert!(draws.bytes("token", 8) == random.bytes("token", 8));
        for again in [
            Box::new(|| _ = draws.id("order")) as Box<dyn FnOnce()>,
            Box::new(|| _ = draws.int("order", 2)),
            Box::new(|| _ = draws.bytes("die", 1)),
        ] {
            let refusal = refused(again);
            assert!(refusal.class == FailureClass::Limit, "{refusal}");
            assert!(
                refusal.text.contains("a phase draws a name once"),
                "{refusal}"
            );
        }
        // The next phase's draws are its own, and the same values.
        let next = Draws::new(draws.seed());
        assert!(next.id("order") == random.id("order"));
    }

    #[test]
    fn a_phase_draws_at_most_draws_max() {
        let draws = Draws::new(SEED);
        for index in 0..DRAWS_MAX {
            draws.int(&format!("n_{index}"), 2);
        }
        let refusal = refused(|| _ = draws.id("one_more"));
        assert!(refusal.class == FailureClass::Limit);
        assert!(
            refusal.text
                == "random.id(\"one_more\"): a phase draws at most 64 values \
                             (random_draws_max); this would be 65",
            "{refusal}"
        );
        // A name drawn already is refused as that, at the limit too.
        let refusal = refused(|| _ = draws.id("n_0"));
        assert!(refusal.text.contains("drawn already"));
    }

    #[test]
    fn a_draw_past_a_limit_is_refused_as_limit() {
        let draws = Draws::new(SEED);
        for refusal in [
            refused(|| _ = draws.id("")),
            refused(|| _ = draws.id(&"n".repeat(RANDOM_NAME_MAX + 1))),
            refused(|| _ = draws.int("x", 0)),
            refused(|| _ = draws.int("x", RANDOM_INT_BOUND_MAX + 1)),
            refused(|| _ = draws.bytes("x", 0)),
            refused(|| _ = draws.bytes("x", RANDOM_BYTES_MAX + 1)),
        ] {
            assert!(refusal.class == FailureClass::Limit, "{refusal}");
        }
        let refusal = refused(|| _ = draws.bytes("x", 257));
        assert!(
            refusal.text == "random.bytes(\"x\", 257): n is 1 to 256 (random_bytes_max)",
            "{refusal}"
        );
        // None of those counted as a draw of its name.
        assert!(draws.bytes("x", RANDOM_BYTES_MAX).len() == RANDOM_BYTES_MAX);
        draws.id(&"n".repeat(RANDOM_NAME_MAX));
    }

    /// `random_vectors.json`: the seed as the server takes it, and every
    /// draw, through the math `Draws` draws with.
    #[test]
    fn random_every_draw() {
        let file = crate::vectors_folder::vector_bytes("random_vectors.json");
        let document = Box::leak(Box::new(json::read(&file, Place::Data).unwrap()));
        let vectors: Value<'static> = document.root();
        let get = |value: Value<'static>, key: &str| value.get(key).unwrap();
        let text = |value: Value<'static>, key: &str| get(value, key).str().unwrap();
        let number = |value: Value<'static>, key: &str| get(value, key).u64().unwrap();
        let hex = |value: Value<'static>, key: &str| {
            let digits = text(value, key).as_bytes();
            assert!(digits.len() % 2 == 0);
            let digits = digits
                .chunks(2)
                .map(|pair| std::str::from_utf8(pair).unwrap());
            digits
                .map(|pair| u8::from_str_radix(pair, 16).unwrap())
                .collect::<Vec<u8>>()
        };
        assert!(text(vectors, "label") == protocol::RANDOM_SEED_LABEL);
        assert!(number(vectors, "name_max") == RANDOM_NAME_MAX as u64);
        assert!(number(vectors, "bytes_max") == protocol::RANDOM_BYTES_MAX as u64);
        assert!(number(vectors, "int_bound_max") == RANDOM_INT_BOUND_MAX);

        // HMAC(key, label ++ [0] ++ reference as 16 bytes little-endian).
        let reference = u128::from_str_radix(text(vectors, "reference"), 16).unwrap();
        let mut message = protocol::RANDOM_SEED_LABEL.as_bytes().to_vec();
        message.push(0);
        message.extend_from_slice(&reference.to_le_bytes());
        let seed = sha256::hmac(&hex(vectors, "key"), &message);
        assert!(seed.to_vec() == hex(vectors, "seed"), "the seed");

        let random = Random::from_seed(seed);
        let ids: Vec<_> = get(vectors, "id").items().unwrap().collect();
        for &case in &ids {
            let name = text(case, "name");
            assert!(
                random.id(name).to_string() == text(case, "id"),
                "id({name})"
            );
        }
        let ints: Vec<_> = get(vectors, "int").items().unwrap().collect();
        for &case in &ints {
            let (name, n) = (text(case, "name"), number(case, "n"));
            let value = get(case, "value").u64().unwrap();
            assert!(u64::from(random.int(name, n)) == value, "int({name}, {n})");
        }
        let bytes: Vec<_> = get(vectors, "bytes").items().unwrap().collect();
        for &case in &bytes {
            let name = text(case, "name");
            let n = usize::try_from(number(case, "n")).unwrap();
            let drawn = random.bytes(name, n);
            assert!(drawn == hex(case, "hex"), "bytes({name}, {n})");
        }
        assert!(
            ids.len() >= 6 && ints.len() >= 30 && bytes.len() >= 30,
            "every case"
        );
    }
}
