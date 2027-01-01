# hello: a page where people say hello

1. Copy this folder to `plugins/hello/`.
2. Add `tables.sql` to the end of `schema.sql`, and again as your next migration.
3. Write `plugins/hello/yours.zig`: the page's heading.

   ```
   pub const heading = "Guests";
   ```

4. Run `kissly check`, and open `/hello`.
