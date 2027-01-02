# The rules

What must hold in the record of builds, whoever asks. Each has a test in
`tests/` that was seen to fail with the rule broken.

1. Nothing reads a build that is not sealed. (`unsealed_unread.test`,
   `sealed_read.test`)
2. No row is changed once written but a build's `sealed`, from 0 to 1.
   (`piece_unchanged.test`, `name_unchanged.test`)
3. A text has one way of being cut in pieces: every piece but the last is
   12,000 bytes. (`one_cut.test`)
4. A file's facts are saved whole or not at all. (`facts_whole.test`)
5. A build's number is greater than every earlier one. (`numbers_grow.test`)
6. A reading is never made twice for one path, text, reader and place where
   the project's Zig runs. (`read_once.test`, `read_by_another.test`)

## Assumptions

- Whoever sends knows the hash of a whole text. A text of one piece is
  compared with it at once. A piece of a longer text cannot be, so one with
  wrong bytes stays under that hash: facts are then refused
  (`facts_differ`), and a source is not noticed until an action reads it.
  Nobody but our own build sends here.
- A file need not be named by the build it is saved in: a reading belongs to
  the text, and not to the build.
