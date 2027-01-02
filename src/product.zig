//! The product's name, where the code uses it as a value. The one word
//! is a word on its own wherever a user reads it: the command, the
//! package a handler imports, the object a page's code calls, and what
//! the program says. Messages hold it as it is, so that what a user was
//! told can be searched for. Everything else has a neutral name
//! (docs/internal/decision-package-naming.md), and tidy refuses the
//! product's there. Another name: `src/scripts/rename_product.py`.

/// What is typed, and the name of its folder among a user's caches.
pub const command = "kissly";

/// What a handler imports. packages/ts/package.json has the same.
pub const package = "kissly";

/// What a page's code calls (`kissly.action`), and the type of a
/// signals script. The engine's own is in packages/client/src/engine.js.
pub const page_object = "kissly";

/// Read by the command on a user's machine, among the variables of
/// every other program.
pub const env_zig = "KISSLY_ZIG";
pub const env_cache = "KISSLY_CACHE";

/// Internal: set by `zig build test-compile` (`compile_compare.zig`) for
/// the builds it compares, and in no help and no guide. The first ends
/// `build` and `dev` when a project's files are written; the second says
/// what makes them (`CompileWith` in cli.zig). With `app` the third is the
/// port the application listens on, and the fourth the file that what it did
/// is written in (`compile_way.zig`).
pub const env_generate_only = "KISSLY_GENERATE_ONLY";
pub const env_compile_with = "KISSLY_COMPILE_WITH";
pub const env_compile_app = "KISSLY_COMPILE_APP";
pub const env_compile_said = "KISSLY_COMPILE_SAID";

/// Names that hold the product's joined to another word, and may: each
/// is outside the code, where only the whole says whose it is.
pub const joined = [_][]const u8{
    env_zig,
    env_cache,
    env_generate_only,
    env_compile_with,
    env_compile_app,
    env_compile_said,
    // Of the install script (src/scripts/install.sh).
    "KISSLY_DIR",
    "KISSLY_VERSION",
    // The files of a release.
    "kissly-x86_64",
    "kissly-aarch64",
    // As install.sh writes either.
    "kissly-$processor",
    // Another package, whose name begins as its does (a test).
    "kissly-extra",
    // A repository, and the site's project at Cloudflare.
    "kissly-devhubdb",
    "kissly-docs",
};

/// Files that say what was: no name is refused in them.
pub const files_of_old_names = [_][]const u8{
    "CHANGELOG.md",
    "HANDOFF.md",
    "docs/internal/decision-package-naming.md",
    "examples/fastify-comparison/port.txt",
    "port.txt",
};

/// Names the product had, each in its words: refused however the words
/// are joined.
pub const retired = [_][]const []const u8{
    &.{ "tiger", "web" },
};
