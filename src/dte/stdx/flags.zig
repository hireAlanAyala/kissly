//! The purpose of `flags` is to define standard behavior for parsing CLI arguments and provide
//! a specific parsing library, implementing this behavior.
//!
//! These are TigerBeetle CLI guidelines:
//!
//!    - The main principle is robustness --- make operator errors harder to make.
//!    - For production usage, avoid defaults.
//!    - Thoroughly validate options.
//!    - In particular, check that no options are repeated.
//!    - Use only long options (`--addresses`).
//!    - Exception: `-h/--help` is allowed.
//!    - Use `--key=value` syntax for an option with an argument.
//!      Don't use `--key value`, as that can be ambiguous (e.g., `--key --verbose`).
//!    - Use subcommand syntax when appropriate.
//!    - Use positional arguments when appropriate.
//!
//! Design choices for this particular `flags` library:
//!
//! - Be a 80% solution. Parsing arguments is a surprisingly vast topic: auto-generated help,
//!   bash completions, typo correction. Rather than providing a definitive solution, `flags`
//!   is just one possible option. It is ok to re-implement arg parsing in a different way, as long
//!   as the CLI guidelines are observed.
//!
//! - No auto-generated help. Zig doesn't expose doc comments through `@typeInfo`, so its hard to
//!   implement auto-help nicely. Additionally, fully hand-crafted `--help` message can be of
//!   higher quality.
//!
//! - Ours: what each error says. TigerBeetle's are a line for whoever wrote the flags; these are
//!   for whoever types them, in the one shape every error of ours has
//!   (docs/internal/decision-error-messages.md): what is wrong with the line that was typed, and
//!   under `= help:` what to type, with the near flag or command named when there is one.
//!
//! - Fatal errors. It might be "cleaner" to use `try` to propagate the error to the caller, but
//!   during early CLI parsing, it is much simpler to terminate the process directly and save the
//!   caller the hassle of propagating errors. The `fatal` function is public, to allow the caller
//!   to run additional validation or parsing using the same error reporting mechanism.
//!
//! - Concise DSL. Most cli parsing is done for ad-hoc tools like benchmarking, where the ability to
//!   quickly add a new argument is valuable. As this is a 80% solution, production code may use
//!   more verbose approach if it gives better UX.
//!
//! - Caller manages ArgsIterator. ArgsIterator owns the backing memory of the args, so we let the
//!   caller to manage the lifetime. The caller should be skipping program name.

const std = @import("std");
const stdx = @import("stdx.zig");
const near = @import("near.zig");
const error_shape = @import("error_shape.zig");
const builtin = @import("builtin");
const assert = std.debug.assert;

/// Format and print an error message to stderr, then exit with an exit code of 1.
/// Ours: what each refusal is called, `error[name]`.
pub const Name = enum {
    command_missing,
    command_unknown,
    argument_missing,
    argument_unknown,
    argument_order,
    argument_repeated,
    argument_empty,
    /// `--port 3000`: the value comes after `=`.
    argument_form,
    /// A value that is none of those the flag takes.
    argument_value,
};

fn fatal(comptime name: Name, comptime fmt_string: []const u8, args: anytype) noreturn {
    // Ours: the one shape of errors.
    comptime error_shape.check(fmt_string ++ "\n");
    const stderr = std.io.getStdErr().writer();
    stderr.print("error[" ++ @tagName(name) ++ "]: " ++ fmt_string ++ "\n", args) catch {};
    // NB: this status must match vsr.FatalReason.cli, but it would be wrong for flags to depend on
    // vsr. The right way would be to parametrize flags by this behavior, and let the caller inject
    // the implementation of fatal function, but let's be pragmatic here and just match the behavior
    // manually.
    std.process.exit(1);
}

/// The program as it was typed, without its folder: what a help line begins with. Set by `parse`,
/// before anything can be refused.
var program_name: []const u8 = "";

/// Parse CLI arguments for commands specified as Zig `struct` or `union(enum)`:
///
/// ```
/// const CLIArgs = union(enum) {
///    start: struct { addresses: []const u8, replica: u32 },
///    format: struct {
///        verbose: bool = false,
///        @"--": void,
///        path: []const u8,
///    },
///
///    pub const help =
///        \\ tigerbeetle start --addresses=<addresses> --replica=<replica>
///        \\ tigerbeetle format [--verbose] <path>
/// }
///
/// const cli_args = parse_commands(&args, CLIArgs);
/// ```
///
/// `@"--"` field is treated specially, it delineates positional arguments.
///
/// If `pub const help` declaration is present, it is used to implement `-h/--help` argument.
///
/// Value parsing can be customized on per-type basis via `parse_flag_value` customization point.
pub fn parse(args: *std.process.ArgIterator, comptime CLIArgs: type) CLIArgs {
    comptime assert(CLIArgs != void);
    program_name = std.fs.path.basename(args.next().?);
    return parse_flags(args, CLIArgs, "");
}

/// `command` is what was typed before: nothing, or the command these are in.
fn parse_commands(
    args: *std.process.ArgIterator,
    comptime Commands: type,
    comptime command: []const u8,
) Commands {
    comptime assert(@typeInfo(Commands) == .@"union");
    comptime assert(std.meta.fields(Commands).len >= 2);

    const names = comptime std.meta.fieldNames(Commands);
    const first_arg = args.next() orelse fatal(
        .command_missing,
        "no command is given\n  = help: the commands are {}",
        .{List{ .names = names, .word = "and" }},
    );

    // NB: help must be declared as *pub* const to be visible here.
    if (@hasDecl(Commands, "help")) {
        if (std.mem.eql(u8, first_arg, "-h") or std.mem.eql(u8, first_arg, "--help")) {
            std.io.getStdOut().writeAll(Commands.help) catch std.process.exit(1);
            std.process.exit(0);
        }
    }

    inline for (comptime std.meta.fields(Commands)) |field| {
        comptime assert(std.mem.indexOfScalar(u8, field.name, '_') == null);
        if (std.mem.eql(u8, first_arg, field.name)) {
            const typed = if (command.len == 0) field.name else command ++ " " ++ field.name;
            return @unionInit(Commands, field.name, parse_flags(args, field.type, typed));
        }
    }
    // Ours: the near one, or all there are.
    if (near.find(names, first_arg)) |name| fatal(
        .command_unknown,
        "`{s}` is not a command\n  = help: write `{}{s}`",
        .{ first_arg, Typed{ .command = command, .more = true }, name },
    );
    fatal(.command_unknown, "`{s}` is not a command\n  = help: the commands are {}", .{
        first_arg, List{ .names = names, .word = "and" },
    });
}

/// Ours: what was typed before the argument that is wrong, as a line to type begins.
const Typed = struct {
    command: []const u8,
    /// Something comes after it.
    more: bool = false,

    pub fn format(typed: Typed, comptime _: []const u8, _: anytype, writer: anytype) !void {
        try writer.writeAll(program_name);
        if (typed.command.len > 0) try writer.print(" {s}", .{typed.command});
        if (typed.more) try writer.writeAll(" ");
    }
};

/// Ours: names as a sentence has them: "a, b and c".
const List = struct {
    names: []const []const u8,
    word: []const u8,
    /// What goes before and after each.
    mark: []const u8 = "",

    pub fn format(list: List, comptime _: []const u8, _: anytype, writer: anytype) !void {
        assert(list.names.len > 0);
        for (list.names, 0..) |name, index| {
            if (index > 0) {
                const last = index == list.names.len - 1;
                if (last) try writer.print(" {s} ", .{list.word}) else try writer.writeAll(", ");
            }
            try writer.print("{s}{s}{s}", .{ list.mark, name, list.mark });
        }
    }
};

/// Ours: an argument that the command has no place for, with the flag it is a mistyping of, or
/// where to read what there is.
fn unexpected(comptime Flags: type, comptime command: []const u8, arg: []const u8) noreturn {
    const names = comptime names_taken(Flags);
    const taker = if (command.len > 0) command else program_name;
    if (Flags != void and std.mem.startsWith(u8, arg, "--")) {
        const name_end = std.mem.indexOfScalar(u8, arg, '=') orelse arg.len;
        if (near.find(names, arg[0..name_end])) |name| {
            const form = if (name_end < arg.len) name else flag_form(Flags, name);
            fatal(.argument_unknown, "`{s}` does not take `{s}`\n  = help: write `{s}{s}`", .{
                taker, arg, form, arg[name_end..],
            });
        }
    }
    if (@typeInfo(Flags) == .@"struct" and @hasDecl(Flags, "help")) {
        fatal(.argument_unknown, "`{s}` does not take `{s}`\n  = help: `{} --help` says what " ++
            "it takes", .{
            taker, arg, Typed{ .command = command },
        });
    }
    if (names.len == 0) {
        fatal(.argument_unknown, "`{s}` does not take `{s}`\n  = help: leave it out: it takes " ++
            "nothing", .{
            taker, arg,
        });
    }
    fatal(.argument_unknown, "`{s}` does not take `{s}`\n  = help: it takes {}", .{
        taker, arg, List{ .names = names, .word = "and" },
    });
}

/// Ours: every flag and place of a command, as each is typed, in the order they are declared.
fn names_taken(comptime Flags: type) []const []const u8 {
    comptime {
        if (Flags == void) return &.{};
        var names: []const []const u8 = &.{};
        var positional = false;
        for (std.meta.fields(Flags)) |field| {
            if (std.mem.eql(u8, field.name, "--")) {
                positional = true;
                continue;
            }
            const name = if (positional) flag_name_positional(field) else flag_name(field);
            names = names ++ [_][]const u8{name};
        }
        return names;
    }
}

/// Ours: how a flag is written with its value: `--port=<n>`, as the command's own help has it,
/// and for one with no help, `--port=<value>`. A flag that takes no value, or a place, is
/// written as its name.
fn flag_form(comptime Flags: type, name: []const u8) []const u8 {
    inline for (std.meta.fields(Flags)) |field| {
        if (comptime std.mem.eql(u8, field.name, "--")) return name;
        const flag = comptime flag_name(field);
        if (std.mem.eql(u8, flag, name)) {
            if (field.type == bool) return flag;
            const value_start = flag ++ "=<";
            if (@hasDecl(Flags, "help")) {
                if (std.mem.indexOf(u8, Flags.help, value_start)) |start| {
                    const end = std.mem.indexOfScalarPos(u8, Flags.help, start, '>').?;
                    return Flags.help[start .. end + 1];
                }
            }
            return value_start ++ "value>";
        }
    }
    unreachable;
}

fn parse_flags(
    args: *std.process.ArgIterator,
    comptime Flags: type,
    comptime command: []const u8,
) Flags {
    @setEvalBranchQuota(5_000);

    if (Flags == void) {
        if (args.next()) |arg| unexpected(Flags, command, arg);
        return {};
    }

    if (@typeInfo(Flags) == .@"union") {
        return parse_commands(args, Flags, command);
    }

    assert(@typeInfo(Flags) == .@"struct");

    const fields = std.meta.fields(Flags);
    comptime var fields_named, const fields_positional, const fields_extended =
        for (fields, 0..) |field, index| {
            if (std.mem.eql(u8, field.name, "--")) {
                assert(field.type == void);
                break .{
                    fields[0..index].*,
                    fields[index + 1 ..].*,
                    index == fields.len - 1,
                };
            }
        } else .{
            fields[0..fields.len].*,
            [_]std.builtin.Type.StructField{},
            false,
        };

    comptime {
        if (fields_positional.len == 0) {
            assert(fields.len == fields_named.len + @intFromBool(fields_extended));
        } else {
            assert(fields.len == fields_named.len + 1 + fields_positional.len);
            assert(!fields_extended);
        }

        // When parsing named arguments, we must consider longer arguments first, such that
        // `--foo-bar=92` is not confused for a misspelled `--foo=92`. Using `std.sort` for
        // comptime-only values does not work, so open-code insertion sort, and comptime assert
        // order during the actual parsing.
        for (fields_named[0..], 0..) |*field_right, i| {
            for (fields_named[0..i]) |*field_left| {
                if (field_left.name.len < field_right.name.len) {
                    std.mem.swap(std.builtin.Type.StructField, field_left, field_right);
                }
            }
        }

        for (fields_named) |field| {
            switch (@typeInfo(field.type)) {
                .bool => {
                    // Boolean flags must have a default.
                    assert(field.defaultValue() != null);
                    assert(field.defaultValue().? == false);
                },
                .optional => |optional| {
                    // Optional flags must have a default.
                    assert(field.defaultValue() != null);
                    assert(field.defaultValue().? == null);

                    assert_valid_value_type(optional.child);
                },
                else => {
                    assert_valid_value_type(field.type);
                },
            }
        }

        var optional_tail: bool = false;
        for (fields_positional) |field| {
            if (field.defaultValue() == null) {
                if (optional_tail) @panic("optional positional arguments must be trailing");
            } else {
                optional_tail = true;
            }
            switch (@typeInfo(field.type)) {
                .optional => |optional| {
                    // optional flags should have a default
                    assert(field.defaultValue() != null);
                    assert(field.defaultValue().? == null);
                    assert_valid_value_type(optional.child);
                },
                else => {
                    assert_valid_value_type(field.type);
                },
            }
        }
    }

    var counts: std.enums.EnumFieldStruct(std.meta.FieldEnum(Flags), u32, 0) = .{};
    var result: Flags = undefined;
    // The first one, once there is one.
    var parsed_positional: ?[]const u8 = null;
    next_arg: while (args.next()) |arg| {
        // Ours: a command says how it is used too, when it has the text
        // (docs/internal/decision-plain-text.md).
        if (@hasDecl(Flags, "help")) {
            if (std.mem.eql(u8, arg, "-h") or std.mem.eql(u8, arg, "--help")) {
                std.io.getStdOut().writeAll(Flags.help) catch std.process.exit(1);
                std.process.exit(0);
            }
        }

        comptime var field_len_prev = std.math.maxInt(usize);
        inline for (fields_named) |field| {
            const flag = comptime flag_name(field);

            comptime assert(field_len_prev >= field.name.len);
            field_len_prev = field.name.len;
            // Ours: a longer word that begins with the flag is another word, and is refused
            // whole, not as this flag with something wrong after it.
            const named = std.mem.startsWith(u8, arg, flag) and
                (arg.len == flag.len or arg[flag.len] == '=');
            if (named) {
                if (parsed_positional) |positional| {
                    // Ours: what to write, which "trailing" alone does not say.
                    fatal(.argument_order, "`{s}` comes after `{s}`, and options come first\n" ++
                        "  = help: write `{s} {s}`", .{ arg, positional, arg, positional });
                }

                @field(counts, field.name) += 1;
                // Ours: the argument after it, for one who wrote `--port 3000`.
                var args_after = args.*;
                const form = flag_form(Flags, flag);
                const flag_value = parse_flag(field.type, flag, form, arg, args_after.next());
                @field(result, field.name) = flag_value;
                continue :next_arg;
            }
        }

        if (fields_positional.len > 0) {
            assert(!fields_extended);
            counts.@"--" += 1;
            switch (counts.@"--" - 1) {
                inline 0...fields_positional.len - 1 => |field_index| {
                    const field = fields_positional[field_index];
                    const flag = comptime flag_name_positional(field);

                    if (arg.len == 0) fatal(.argument_empty, "`{s}` is empty\n" ++
                        "  = help: write what it is; a variable that is not set gives nothing", .{
                        flag,
                    });
                    // Prevent ambiguity between a flag and positional argument value. We could add
                    // support for bare ` -- ` as a disambiguation mechanism once we have a real
                    // use-case.
                    if (arg[0] == '-') unexpected(Flags, command, arg);
                    if (parsed_positional == null) parsed_positional = arg;

                    @field(result, field.name) =
                        parse_value(field.type, flag, flag, arg);
                    continue :next_arg;
                },
                else => {}, // Fall-through to the unexpected argument error.
            }
        } else {
            if (fields_extended) {
                if (std.mem.eql(u8, arg, "--")) {
                    break;
                } else {
                    if (std.mem.startsWith(u8, arg, "-")) unexpected(Flags, command, arg);
                    fatal(.argument_unknown, "`{s}` does not take `{s}`\n" ++
                        "  = help: what is passed on comes after `--`: write `-- {s}`", .{
                        if (command.len > 0) command else program_name, arg, arg,
                    });
                }
            }
        }

        unexpected(Flags, command, arg);
    }
    if (!fields_extended) assert(args.next() == null);

    // Ours: everything that is missing is said at once.
    var missing: stdx.BoundedArrayType([]const u8, fields.len) = .{};
    inline for (fields_named) |field| {
        const flag = comptime flag_name(field);
        switch (@field(counts, field.name)) {
            0 => if (field.defaultValue()) |default| {
                @field(result, field.name) = default;
            } else {
                missing.push(flag_form(Flags, flag));
            },
            1 => {},
            else => fatal(.argument_repeated, "`{s}` is given more than once\n  = help: leave " ++
                "one", .{flag}),
        }
    }

    if (fields_positional.len > 0) {
        assert(counts.@"--" <= fields_positional.len);
        inline for (fields_positional, 0..) |field, field_index| {
            if (field_index >= counts.@"--") {
                const flag = comptime flag_name_positional(field);
                if (field.defaultValue()) |default| {
                    @field(result, field.name) = default;
                } else {
                    missing.push(flag);
                }
            }
        }
    }
    if (missing.count() > 0) needed(Flags, command, missing.const_slice());

    return result;
}

/// Ours: what was not given, and has to be.
fn needed(
    comptime Flags: type,
    comptime command: []const u8,
    missing: []const []const u8,
) noreturn {
    const list: List = .{ .names = missing, .word = "and", .mark = "`" };
    const taker = if (command.len > 0) command else program_name;
    if (@hasDecl(Flags, "help")) {
        fatal(.argument_missing, "`{s}` needs {}\n  = help: `{} --help` says what it is, with " ++
            "an example", .{
            taker, list, Typed{ .command = command },
        });
    }
    fatal(.argument_missing, "`{s}` needs {}\n  = help: write it after `{}`", .{
        taker, list, Typed{ .command = command },
    });
}

fn assert_valid_value_type(comptime T: type) void {
    comptime {
        if (T == []const u8 or T == [:0]const u8 or @typeInfo(T) == .int) return;
        if (@hasDecl(T, "parse_flag_value")) return;

        if (@typeInfo(T) == .@"enum") {
            const info = @typeInfo(T).@"enum";
            assert(info.is_exhaustive);
            assert(info.fields.len >= 2);
            return;
        }

        @compileError("flags: unsupported type: " ++ @typeName(T));
    }
}

/// Parse, e.g., `--cluster=123` into `123` integer
fn parse_flag(
    comptime T: type,
    flag: []const u8,
    form: []const u8,
    arg: [:0]const u8,
    arg_next: ?[]const u8,
) T {
    assert(flag[0] == '-' and flag[1] == '-');

    if (T == bool) {
        if (std.mem.eql(u8, arg, flag)) {
            // Bool argument may not have a value.
            return true;
        }
    }

    const value = parse_flag_split_value(flag, form, arg, arg_next);
    assert(value.len > 0);
    return parse_value(T, flag, form, value);
}

/// Splits the value part from a `--arg=value` syntax.
fn parse_flag_split_value(
    flag: []const u8,
    form: []const u8,
    arg: [:0]const u8,
    arg_next: ?[]const u8,
) [:0]const u8 {
    assert(flag[0] == '-' and flag[1] == '-');
    assert(std.mem.startsWith(u8, arg, flag));

    const value = arg[flag.len..];
    if (value.len == 0) {
        // Ours: the line to write, with the value that was given apart.
        const what = "`{s}` is given its value with `=`\n  = help: write ";
        if (arg_next) |next| {
            if (next.len > 0 and next[0] != '-') {
                fatal(.argument_form, what ++ "`{s}={s}`", .{ flag, flag, next });
            }
        }
        fatal(.argument_form, what ++ "`{s}`", .{ flag, form });
    }
    assert(value[0] == '=');
    if (value.len == 1) {
        fatal(.argument_empty, "`{s}` has no value\n" ++
            "  = help: write `{s}`; a variable that is not set gives nothing", .{ arg, form });
    }
    return value[1..];
}

fn parse_value(comptime T: type, flag: []const u8, form: []const u8, value: [:0]const u8) T {
    assert((flag[0] == '-' and flag[1] == '-') or flag[0] == '<');
    assert(value.len > 0);

    const V = switch (@typeInfo(T)) {
        .optional => |optional| optional.child,
        else => T,
    };

    if (V == []const u8 or V == [:0]const u8) return value;
    if (V == bool) return parse_value_bool(flag, value);
    if (@typeInfo(V) == .int) return parse_value_int(V, flag, form, value);
    if (@typeInfo(V) == .@"enum") return parse_value_enum(V, flag, value);
    if (@hasDecl(V, "parse_flag_value")) {

        // Contracts:
        // - Input string is guaranteed to be not empty.
        // - Output diagnostic must point to statically-allocated data.
        // - Diagnostic must start with a lower case letter.
        // - Diagnostic must end with a ':' (it will be concatenated with original input).
        // - (static_diagnostic != null) iff error.InvalidFlagValue is returned.
        const parse_flag_value: fn (
            string: []const u8,
            static_diagnostic: *?[]const u8,
        ) error{InvalidFlagValue}!V = V.parse_flag_value;

        var diagnostic: ?[]const u8 = null;
        if (parse_flag_value(value, &diagnostic)) |result| {
            assert(diagnostic == null);
            return result;
        } else |err| switch (err) {
            error.InvalidFlagValue => {
                const message = diagnostic.?;
                assert(std.ascii.isLower(message[0]));
                assert(message[message.len - 1] == ':');
                fatal(.argument_value, "`{s}`: {s} `{s}`\n" ++
                    "  = help: write it as `{s}`", .{ flag, message, value, form });
            },
        }
    }
    comptime unreachable;
}

/// Parse string value into an integer, providing a nice error message for the user.
fn parse_value_int(
    comptime T: type,
    flag: []const u8,
    form: []const u8,
    value: [:0]const u8,
) T {
    assert((flag[0] == '-' and flag[1] == '-') or flag[0] == '<');

    // Support only unsigned integers, as a conservative choice.
    comptime assert(@typeInfo(T).int.signedness == .unsigned);
    // Ours: one text for a number that is too large and for what is none: the range is what
    // mends both.
    return stdx.parse_int(T, value, .{ .allow_separators = true }) catch |err| switch (err) {
        error.Overflow, error.InvalidCharacter => fatal(
            .argument_value,
            "`{s}` is a whole number, 0 to {d}, and `{s}` is not\n" ++
                "  = help: write one in its place, `{s}`",
            .{ flag, std.math.maxInt(T), value, form },
        ),
        error.LeadingZero => fatal(
            .argument_value,
            "`{s}` is a number with no zero before it, and `{s}` has one\n" ++
                "  = help: write it without, `{s}`",
            .{ flag, value, form },
        ),
    };
}

fn parse_value_bool(flag: []const u8, value: [:0]const u8) bool {
    return switch (parse_value_enum(
        enum {
            true,
            false,
        },
        flag,
        value,
    )) {
        .true => true,
        .false => false,
    };
}

fn parse_value_enum(comptime E: type, flag: []const u8, value: [:0]const u8) E {
    assert((flag[0] == '-' and flag[1] == '-') or flag[0] == '<');
    comptime assert(@typeInfo(E).@"enum".is_exhaustive);

    if (std.meta.stringToEnum(E, value)) |choice| return choice;
    const names = comptime std.meta.fieldNames(E);
    const list: List = .{ .names = names, .word = "or" };
    const what = "`{s}` is {}, and `{s}` is none of them\n  = help: write ";
    if (near.find(names, value)) |name| {
        fatal(.argument_value, what ++ "`{s}{s}{s}`", .{
            flag,                            list, value, if (flag[0] == '-') flag else "",
            if (flag[0] == '-') "=" else "", name,
        });
    }
    fatal(.argument_value, what ++ "one of them in its place", .{ flag, list, value });
}

fn flag_name(comptime field: std.builtin.Type.StructField) []const u8 {
    return comptime blk: {
        assert(!std.mem.eql(u8, field.name, "-"));
        assert(!std.mem.eql(u8, field.name, "--"));

        var result: []const u8 = "--";
        var index = 0;
        while (std.mem.indexOfScalar(u8, field.name[index..], '_')) |i| {
            result = result ++ field.name[index..][0..i] ++ "-";
            index = index + i + 1;
        }
        result = result ++ field.name[index..];
        break :blk result;
    };
}

test flag_name {
    const field = @typeInfo(struct { statsd: bool }).@"struct".fields[0];
    try std.testing.expectEqualStrings(flag_name(field), "--statsd");
}

fn flag_name_positional(comptime field: std.builtin.Type.StructField) []const u8 {
    comptime assert(std.mem.indexOfScalar(u8, field.name, '_') == null);
    return "<" ++ field.name ++ ">";
}

/// Fuzz parse_flag_value function:
///
/// - Check that ok cases return a value.
/// - Check that err cases return an error with a properly formatted diagnostics.
/// - Check that the diagnostic contains specified substring
/// - Random tests with the input alphabet seeded from explicit cases.
/// - Random tests with uniform input.
pub fn parse_flag_value_fuzz(
    comptime T: type,
    parse_flag_value: fn ([]const u8, *?[]const u8) error{InvalidFlagValue}!T,
    cases: struct {
        ok: []const struct { []const u8, T },
        err: []const struct { []const u8, []const u8 },
    },
) !void {
    comptime assert(T.parse_flag_value == parse_flag_value);

    const test_count = 50_000;
    const string_size_max = 32;

    const gpa = std.testing.allocator;
    var prng = stdx.PRNG.from_seed_testing();

    for (cases.ok) |case| {
        const string, const want = case;
        assert(string.len > 0);

        var diagnostic: ?[]const u8 = null;
        const got = try parse_flag_value(string, &diagnostic);
        assert(diagnostic == null);
        try std.testing.expectEqual(want, got);
    }

    for (cases.err) |case| {
        const string, const want_message = case;
        assert(string.len > 0); // Empty value are rejected early.

        var diagnostic: ?[]const u8 = null;
        if (parse_flag_value(string, &diagnostic)) |value| {
            std.debug.print("expected an error, got value: input='{s}', value={}", .{
                string,
                value,
            });
            return error.TestUnexpectedResult;
        } else |err| switch (err) {
            error.InvalidFlagValue => {
                try parse_flag_value_check_diagnostic(string, diagnostic);
                if (stdx.cut(diagnostic.?, want_message) == null) {
                    std.debug.print(
                        "expected diagnostic to contain substring='{s}' diagnostic='{s}'",
                        .{ want_message, diagnostic.? },
                    );
                    return error.TestUnexpectedResult;
                }
            },
        }
    }

    var corpus: std.ArrayListUnmanaged(u8) = .empty;
    defer corpus.deinit(gpa);

    for (cases.ok) |case| try corpus.appendSlice(gpa, case[0]);
    for (cases.err) |case| try corpus.appendSlice(gpa, case[0]);
    for (0..5) |_| try corpus.append(gpa, prng.int(u8));

    std.mem.sort(u8, corpus.items, {}, std.sort.asc(u8));

    const alphabet = unique(corpus.items);

    var string_buffer: [string_size_max]u8 = @splat(0);
    for (0..test_count) |_| {
        const string_size = prng.range_inclusive(usize, 1, string_size_max);
        const string = string_buffer[0..string_size];
        assert(string.len > 0);
        if (prng.boolean()) {
            for (string) |*c| c.* = alphabet[prng.index(alphabet)];
        } else {
            for (string) |*c| c.* = prng.int(u8);
        }

        var diagnostic: ?[]const u8 = null;
        if (parse_flag_value(string, &diagnostic)) |_| {
            assert(diagnostic == null);
        } else |err| switch (err) {
            error.InvalidFlagValue => try parse_flag_value_check_diagnostic(string, diagnostic),
        }
    }
}

fn parse_flag_value_check_diagnostic(string: []const u8, diagnostic: ?[]const u8) !void {
    const message = diagnostic orelse {
        std.debug.print("expected a diagnostic: string='{s}'", .{string});
        return error.TestUnexpectedResult;
    };
    if (!(message.len > 0 and
        std.ascii.isLower(message[0]) and
        message[message.len - 1] == ':'))
    {
        std.debug.print("wrong diagnostic format: string='{s}' diagnostic='{s}'", .{
            string,
            message,
        });
        return error.TestUnexpectedResult;
    }
}

fn unique(sorted: []u8) []u8 {
    assert(sorted.len > 0);

    var count: usize = 1;
    for (1..sorted.len) |index| {
        assert(sorted[count - 1] <= sorted[index]);
        if (sorted[count - 1] == sorted[index]) {
            // Duplicate! Skip to the next index.
        } else {
            sorted[count] = sorted[index];
            count += 1;
        }
    }

    return sorted[0..count];
}

// CLI parsing makes a liberal use of `fatal`, so testing it within the process is impossible. We
// test it out of process by:
//   - using Zig compiler to build this very file as an executable in a temporary directory,
//   - running the following main with various args and capturing stdout, stderr, and the exit code.
//   - asserting that the captured values are correct.
// For production builds, don't include the main function.
// This is `if __name__ == "__main__":` at comptime!
pub const main =
    if (@import("root") != @This()) {} else struct {
        const CLIArgs = union(enum) {
            empty,
            prefix: struct {
                foo: u8 = 0,
                foo_bar: u8 = 0,
                opt: bool = false,
                option: bool = false,
            },
            positional: struct {
                flag: bool = false,

                @"--": void,
                p1: []const u8,
                p2: []const u8,
                p3: ?u32 = null,
                p4: ?u32 = null,
            },
            extended: struct {
                flag: bool = false,
                @"--": void,
            },
            required: struct {
                foo: u8,
                bar: u8,

                pub const help =
                    \\required help
                    \\  --bar=<n>  a number
                    \\
                ;
            },
            values: struct {
                int: u32 = 0,
                size: stdx.ByteSize = .{ .value = 0 },
                boolean: bool = false,
                path: []const u8 = "not-set",
                optional: ?[]const u8 = null,
                choice: enum { marlowe, shakespeare } = .marlowe,
            },
            subcommand: union(enum) {
                pub const help =
                    \\subcommand help
                    \\
                ;

                c1: struct { a: bool = false },
                c2: struct { b: bool = false },
            },

            pub const help =
                \\ flags-test-program [flags]
                \\
            ;
        };

        fn main() !void {
            var gpa_allocator = std.heap.GeneralPurposeAllocator(.{}){};
            const gpa = gpa_allocator.allocator();

            var args = try std.process.argsWithAllocator(gpa);
            defer args.deinit();

            const cli_args = parse(&args, CLIArgs);

            const stdout = std.io.getStdOut();
            const out_stream = stdout.writer();
            switch (cli_args) {
                .empty => try out_stream.print("empty\n", .{}),
                .prefix => |values| {
                    try out_stream.print("foo: {}\n", .{values.foo});
                    try out_stream.print("foo-bar: {}\n", .{values.foo_bar});
                    try out_stream.print("opt: {}\n", .{values.opt});
                    try out_stream.print("option: {}\n", .{values.option});
                },
                .positional => |values| {
                    try out_stream.print("p1: {s}\n", .{values.p1});
                    try out_stream.print("p2: {s}\n", .{values.p2});
                    try out_stream.print("p3: {?}\n", .{values.p3});
                    try out_stream.print("p4: {?}\n", .{values.p4});
                    try out_stream.print("flag: {}\n", .{values.flag});
                },
                .extended => |values| {
                    try out_stream.print("flag: {}\n", .{values.flag});
                    while (args.next()) |arg| try out_stream.print("arg: {s}\n", .{arg});
                },
                .required => |required| {
                    try out_stream.print("foo: {}\n", .{required.foo});
                    try out_stream.print("bar: {}\n", .{required.bar});
                },
                .values => |values| {
                    try out_stream.print("int: {}\n", .{values.int});
                    try out_stream.print("size: {}\n", .{values.size.bytes()});
                    try out_stream.print("boolean: {}\n", .{values.boolean});
                    try out_stream.print("path: {s}\n", .{values.path});
                    try out_stream.print("optional: {?s}\n", .{values.optional});
                    try out_stream.print("choice: {?s}\n", .{@tagName(values.choice)});
                },
                .subcommand => |values| {
                    switch (values) {
                        .c1 => |c1| try out_stream.print("c1.a: {}\n", .{c1.a}),
                        .c2 => |c2| try out_stream.print("c2.b: {}\n", .{c2.b}),
                    }
                },
            }
        }
    }.main;

test "flags" {
    const Snap = stdx.Snap;
    // Principled divergence from TB: TB's stdx lives at src/stdx/;
    // we vendor it at src/dte/stdx/. Snap path matches layout.
    const module_path = "src/dte/stdx";
    const snap = Snap.snap_fn(module_path);

    const T = struct {
        const T = @This();

        gpa: std.mem.Allocator,
        tmp_dir: std.testing.TmpDir,
        output_buf: std.ArrayList(u8),
        flags_exe_buf: *[std.fs.max_path_bytes]u8,
        flags_exe: []const u8,

        fn init(gpa: std.mem.Allocator) !T {
            // TODO: Avoid std.posix.getenv() as it currently causes a linker error on windows.
            // See: https://github.com/ziglang/zig/issues/8456
            const zig_exe = try std.process.getEnvVarOwned(gpa, "ZIG_EXE"); // Set by build.zig
            defer gpa.free(zig_exe);

            var tmp_dir = std.testing.tmpDir(.{});
            errdefer tmp_dir.cleanup();

            const tmp_dir_path = try std.fs.path.join(gpa, &.{
                ".zig-cache",
                "tmp",
                &tmp_dir.sub_path,
            });
            defer gpa.free(tmp_dir_path);

            const output_buf = std.ArrayList(u8).init(gpa);
            errdefer output_buf.deinit();

            const flags_exe_buf = try gpa.create([std.fs.max_path_bytes]u8);
            errdefer gpa.destroy(flags_exe_buf);

            { // Compile this file as an executable!
                const path_relative = try std.fs.path.join(gpa, &.{
                    module_path,
                    @src().file,
                });
                defer gpa.free(path_relative);

                const this_file = try std.fs.cwd().realpath(
                    path_relative,
                    flags_exe_buf,
                );
                const argv = [_][]const u8{ zig_exe, "build-exe", this_file };
                const exec_result = try std.process.Child.run(.{
                    .allocator = gpa,
                    .argv = &argv,
                    .cwd = tmp_dir_path,
                });
                defer gpa.free(exec_result.stdout);
                defer gpa.free(exec_result.stderr);

                if (exec_result.term.Exited != 0) {
                    std.debug.print("{s}{s}", .{ exec_result.stdout, exec_result.stderr });
                    return error.FailedToCompile;
                }
            }

            const flags_exe = try tmp_dir.dir.realpath(
                "flags" ++ comptime builtin.target.exeFileExt(),
                flags_exe_buf,
            );

            const sanity_check = try std.fs.openFileAbsolute(flags_exe, .{});
            sanity_check.close();

            return .{
                .gpa = gpa,
                .tmp_dir = tmp_dir,
                .output_buf = output_buf,
                .flags_exe_buf = flags_exe_buf,
                .flags_exe = flags_exe,
            };
        }

        fn deinit(t: *T) void {
            t.gpa.destroy(t.flags_exe_buf);
            t.output_buf.deinit();
            t.tmp_dir.cleanup();
            t.* = undefined;
        }

        fn check(t: *T, cli: []const []const u8, want: Snap) !void {
            const argv = try t.gpa.alloc([]const u8, cli.len + 1);
            defer t.gpa.free(argv);

            argv[0] = t.flags_exe;
            for (argv[1..], 0..) |*arg, i| {
                arg.* = cli[i];
            }
            if (cli.len > 0) {
                assert(argv[argv.len - 1].ptr == cli[cli.len - 1].ptr);
            }

            const exec_result = try std.process.Child.run(.{
                .allocator = t.gpa,
                .argv = argv,
            });
            defer t.gpa.free(exec_result.stdout);
            defer t.gpa.free(exec_result.stderr);

            t.output_buf.clearRetainingCapacity();

            if (exec_result.term.Exited != 0) {
                try t.output_buf.writer().print("status: {}\n", .{exec_result.term.Exited});
            }
            if (exec_result.stdout.len > 0) {
                try t.output_buf.writer().print("stdout:\n{s}", .{exec_result.stdout});
            }
            if (exec_result.stderr.len > 0) {
                try t.output_buf.writer().print("stderr:\n{s}", .{exec_result.stderr});
            }

            try want.diff(t.output_buf.items);
        }
    };

    var t = try T.init(std.testing.allocator);
    defer t.deinit();

    // Test-cases are roughly in the source order of the corresponding features.

    try t.check(&.{"empty"}, snap(@src(),
        \\stdout:
        \\empty
        \\
    ));

    try t.check(&.{}, snap(@src(),
        \\status: 1
        \\stderr:
        \\error[command_missing]: no command is given
        \\  = help: the commands are empty, prefix, positional, extended, required, values and subcommand
        \\
    ));

    try t.check(&.{"-h"}, snap(@src(),
        \\stdout:
        \\ flags-test-program [flags]
        \\
    ));

    try t.check(&.{"--help"}, snap(@src(),
        \\stdout:
        \\ flags-test-program [flags]
        \\
    ));

    try t.check(&.{""}, snap(@src(),
        \\status: 1
        \\stderr:
        \\error[command_unknown]: `` is not a command
        \\  = help: the commands are empty, prefix, positional, extended, required, values and subcommand
        \\
    ));

    try t.check(&.{"bogus"}, snap(@src(),
        \\status: 1
        \\stderr:
        \\error[command_unknown]: `bogus` is not a command
        \\  = help: the commands are empty, prefix, positional, extended, required, values and subcommand
        \\
    ));

    try t.check(&.{"--int=92"}, snap(@src(),
        \\status: 1
        \\stderr:
        \\error[command_unknown]: `--int=92` is not a command
        \\  = help: the commands are empty, prefix, positional, extended, required, values and subcommand
        \\
    ));

    try t.check(&.{ "empty", "--help" }, snap(@src(),
        \\status: 1
        \\stderr:
        \\error[argument_unknown]: `empty` does not take `--help`
        \\  = help: leave it out: it takes nothing
        \\
    ));

    try t.check(&.{ "prefix", "--foo=92" }, snap(@src(),
        \\stdout:
        \\foo: 92
        \\foo-bar: 0
        \\opt: false
        \\option: false
        \\
    ));

    try t.check(&.{ "prefix", "--foo-bar=92" }, snap(@src(),
        \\stdout:
        \\foo: 0
        \\foo-bar: 92
        \\opt: false
        \\option: false
        \\
    ));

    try t.check(&.{ "prefix", "--foo-baz=92" }, snap(@src(),
        \\status: 1
        \\stderr:
        \\error[argument_unknown]: `prefix` does not take `--foo-baz=92`
        \\  = help: write `--foo-bar=92`
        \\
    ));

    // Ours: a flag that is near, and a value given apart.
    try t.check(&.{ "prefix", "--fooo=92" }, snap(@src(),
        \\status: 1
        \\stderr:
        \\error[argument_unknown]: `prefix` does not take `--fooo=92`
        \\  = help: write `--foo=92`
        \\
    ));

    try t.check(&.{ "prefix", "--foo", "92" }, snap(@src(),
        \\status: 1
        \\stderr:
        \\error[argument_form]: `--foo` is given its value with `=`
        \\  = help: write `--foo=92`
        \\
    ));

    try t.check(&.{ "prefix", "--foo", "--opt" }, snap(@src(),
        \\status: 1
        \\stderr:
        \\error[argument_form]: `--foo` is given its value with `=`
        \\  = help: write `--foo=<value>`
        \\
    ));

    try t.check(&.{ "prefix", "--boo" }, snap(@src(),
        \\status: 1
        \\stderr:
        \\error[argument_unknown]: `prefix` does not take `--boo`
        \\  = help: write `--foo=<value>`
        \\
    ));

    try t.check(&.{ "required", "--ber=2" }, snap(@src(),
        \\status: 1
        \\stderr:
        \\error[argument_unknown]: `required` does not take `--ber=2`
        \\  = help: write `--bar=2`
        \\
    ));

    try t.check(&.{ "required", "--bar" }, snap(@src(),
        \\status: 1
        \\stderr:
        \\error[argument_form]: `--bar` is given its value with `=`
        \\  = help: write `--bar=<n>`
        \\
    ));

    try t.check(&.{ "values", "--choice=marlow" }, snap(@src(),
        \\status: 1
        \\stderr:
        \\error[argument_value]: `--choice` is marlowe or shakespeare, and `marlow` is none of them
        \\  = help: write `--choice=marlowe`
        \\
    ));

    try t.check(&.{ "position", "x" }, snap(@src(),
        \\status: 1
        \\stderr:
        \\error[command_unknown]: `position` is not a command
        \\  = help: write `flags positional`
        \\
    ));

    try t.check(&.{"required"}, snap(@src(),
        \\status: 1
        \\stderr:
        \\error[argument_missing]: `required` needs `--foo=<value>` and `--bar=<n>`
        \\  = help: `flags required --help` says what it is, with an example
        \\
    ));

    try t.check(&.{ "prefix", "--opt" }, snap(@src(),
        \\stdout:
        \\foo: 0
        \\foo-bar: 0
        \\opt: true
        \\option: false
        \\
    ));

    try t.check(&.{ "prefix", "--option" }, snap(@src(),
        \\stdout:
        \\foo: 0
        \\foo-bar: 0
        \\opt: false
        \\option: true
        \\
    ));

    try t.check(&.{ "prefix", "--optx" }, snap(@src(),
        \\status: 1
        \\stderr:
        \\error[argument_unknown]: `prefix` does not take `--optx`
        \\  = help: write `--opt`
        \\
    ));

    try t.check(&.{ "positional", "x", "y" }, snap(@src(),
        \\stdout:
        \\p1: x
        \\p2: y
        \\p3: null
        \\p4: null
        \\flag: false
        \\
    ));

    try t.check(&.{ "positional", "x", "y", "1" }, snap(@src(),
        \\stdout:
        \\p1: x
        \\p2: y
        \\p3: 1
        \\p4: null
        \\flag: false
        \\
    ));

    try t.check(&.{ "positional", "x", "y", "1", "2" }, snap(@src(),
        \\stdout:
        \\p1: x
        \\p2: y
        \\p3: 1
        \\p4: 2
        \\flag: false
        \\
    ));

    try t.check(&.{"positional"}, snap(@src(),
        \\status: 1
        \\stderr:
        \\error[argument_missing]: `positional` needs `<p1>` and `<p2>`
        \\  = help: write it after `flags positional`
        \\
    ));

    try t.check(&.{ "positional", "x" }, snap(@src(),
        \\status: 1
        \\stderr:
        \\error[argument_missing]: `positional` needs `<p2>`
        \\  = help: write it after `flags positional`
        \\
    ));

    try t.check(&.{ "positional", "x", "y", "z" }, snap(@src(),
        \\status: 1
        \\stderr:
        \\error[argument_value]: `<p3>` is a whole number, 0 to 4294967295, and `z` is not
        \\  = help: write one in its place, `<p3>`
        \\
    ));

    try t.check(&.{ "positional", "x", "y", "1", "2", "3" }, snap(@src(),
        \\status: 1
        \\stderr:
        \\error[argument_unknown]: `positional` does not take `3`
        \\  = help: it takes --flag, <p1>, <p2>, <p3> and <p4>
        \\
    ));

    try t.check(&.{ "positional", "" }, snap(@src(),
        \\status: 1
        \\stderr:
        \\error[argument_empty]: `<p1>` is empty
        \\  = help: write what it is; a variable that is not set gives nothing
        \\
    ));

    try t.check(&.{ "positional", "x", "--flag" }, snap(@src(),
        \\status: 1
        \\stderr:
        \\error[argument_order]: `--flag` comes after `x`, and options come first
        \\  = help: write `--flag x`
        \\
    ));

    try t.check(&.{ "positional", "x", "--flag", "y" }, snap(@src(),
        \\status: 1
        \\stderr:
        \\error[argument_order]: `--flag` comes after `x`, and options come first
        \\  = help: write `--flag x`
        \\
    ));

    try t.check(&.{ "positional", "--flag", "x", "y" }, snap(@src(),
        \\stdout:
        \\p1: x
        \\p2: y
        \\p3: null
        \\p4: null
        \\flag: true
        \\
    ));

    try t.check(&.{ "positional", "--", "x", "y" }, snap(@src(),
        \\status: 1
        \\stderr:
        \\error[argument_unknown]: `positional` does not take `--`
        \\  = help: it takes --flag, <p1>, <p2>, <p3> and <p4>
        \\
    ));

    try t.check(&.{ "positional", "--flak", "x", "y" }, snap(@src(),
        \\status: 1
        \\stderr:
        \\error[argument_unknown]: `positional` does not take `--flak`
        \\  = help: write `--flag`
        \\
    ));

    try t.check(&.{ "required", "--foo=1", "--bar=2" }, snap(@src(),
        \\stdout:
        \\foo: 1
        \\bar: 2
        \\
    ));

    try t.check(&.{ "required", "--surprise" }, snap(@src(),
        \\status: 1
        \\stderr:
        \\error[argument_unknown]: `required` does not take `--surprise`
        \\  = help: `flags required --help` says what it takes
        \\
    ));

    // Ours: a command's own help, wherever it is asked for.
    for ([_][]const []const u8{
        &.{ "required", "--help" },
        &.{ "required", "--foo=1", "-h" },
    }) |cli| try t.check(cli, snap(@src(),
        \\stdout:
        \\required help
        \\  --bar=<n>  a number
        \\
    ));

    try t.check(&.{ "required", "--foo=1" }, snap(@src(),
        \\status: 1
        \\stderr:
        \\error[argument_missing]: `required` needs `--bar=<n>`
        \\  = help: `flags required --help` says what it is, with an example
        \\
    ));

    try t.check(&.{ "required", "--foo=1", "--bar=2", "--foo=3" }, snap(@src(),
        \\status: 1
        \\stderr:
        \\error[argument_repeated]: `--foo` is given more than once
        \\  = help: leave one
        \\
    ));

    try t.check(&.{
        "values",
        "--int=92",
        "--size=1GiB",
        "--boolean",
        "--path=/home",
        "--optional=some",
        "--choice=shakespeare",
    }, snap(@src(),
        \\stdout:
        \\int: 92
        \\size: 1073741824
        \\boolean: true
        \\path: /home
        \\optional: some
        \\choice: shakespeare
        \\
    ));

    try t.check(&.{"values"}, snap(@src(),
        \\stdout:
        \\int: 0
        \\size: 0
        \\boolean: false
        \\path: not-set
        \\optional: null
        \\choice: marlowe
        \\
    ));

    try t.check(&.{ "values", "--boolean=true" }, snap(@src(),
        \\stdout:
        \\int: 0
        \\size: 0
        \\boolean: true
        \\path: not-set
        \\optional: null
        \\choice: marlowe
        \\
    ));

    try t.check(&.{ "values", "--boolean=false" }, snap(@src(),
        \\stdout:
        \\int: 0
        \\size: 0
        \\boolean: false
        \\path: not-set
        \\optional: null
        \\choice: marlowe
        \\
    ));

    try t.check(&.{ "values", "--boolean=foo" }, snap(@src(),
        \\status: 1
        \\stderr:
        \\error[argument_value]: `--boolean` is true or false, and `foo` is none of them
        \\  = help: write one of them in its place
        \\
    ));

    try t.check(&.{ "values", "--int" }, snap(@src(),
        \\status: 1
        \\stderr:
        \\error[argument_form]: `--int` is given its value with `=`
        \\  = help: write `--int=<value>`
        \\
    ));

    try t.check(&.{ "values", "--int:" }, snap(@src(),
        \\status: 1
        \\stderr:
        \\error[argument_unknown]: `values` does not take `--int:`
        \\  = help: write `--int=<value>`
        \\
    ));

    try t.check(&.{ "values", "--int=" }, snap(@src(),
        \\status: 1
        \\stderr:
        \\error[argument_empty]: `--int=` has no value
        \\  = help: write `--int=<value>`; a variable that is not set gives nothing
        \\
    ));

    try t.check(&.{ "values", "--int=-92" }, snap(@src(),
        \\status: 1
        \\stderr:
        \\error[argument_value]: `--int` is a whole number, 0 to 4294967295, and `-92` is not
        \\  = help: write one in its place, `--int=<value>`
        \\
    ));

    try t.check(&.{ "values", "--int=092" }, snap(@src(),
        \\status: 1
        \\stderr:
        \\error[argument_value]: `--int` is a number with no zero before it, and `092` has one
        \\  = help: write it without, `--int=<value>`
        \\
    ));

    try t.check(&.{ "values", "--int=_92" }, snap(@src(),
        \\status: 1
        \\stderr:
        \\error[argument_value]: `--int` is a whole number, 0 to 4294967295, and `_92` is not
        \\  = help: write one in its place, `--int=<value>`
        \\
    ));

    try t.check(&.{ "values", "--int=92_" }, snap(@src(),
        \\status: 1
        \\stderr:
        \\error[argument_value]: `--int` is a whole number, 0 to 4294967295, and `92_` is not
        \\  = help: write one in its place, `--int=<value>`
        \\
    ));

    try t.check(&.{ "values", "--int=92" }, snap(@src(),
        \\stdout:
        \\int: 92
        \\size: 0
        \\boolean: false
        \\path: not-set
        \\optional: null
        \\choice: marlowe
        \\
    ));

    try t.check(&.{ "values", "--int=900_200" }, snap(@src(),
        \\stdout:
        \\int: 900200
        \\size: 0
        \\boolean: false
        \\path: not-set
        \\optional: null
        \\choice: marlowe
        \\
    ));

    try t.check(&.{ "values", "--int=XCII" }, snap(@src(),
        \\status: 1
        \\stderr:
        \\error[argument_value]: `--int` is a whole number, 0 to 4294967295, and `XCII` is not
        \\  = help: write one in its place, `--int=<value>`
        \\
    ));

    try t.check(&.{ "values", "--int=44444444444444444444" }, snap(@src(),
        \\status: 1
        \\stderr:
        \\error[argument_value]: `--int` is a whole number, 0 to 4294967295, and `44444444444444444444` is not
        \\  = help: write one in its place, `--int=<value>`
        \\
    ));

    try t.check(&.{ "values", "--int=-0" }, snap(@src(),
        \\status: 1
        \\stderr:
        \\error[argument_value]: `--int` is a whole number, 0 to 4294967295, and `-0` is not
        \\  = help: write one in its place, `--int=<value>`
        \\
    ));

    try t.check(&.{ "values", "--int=+0" }, snap(@src(),
        \\status: 1
        \\stderr:
        \\error[argument_value]: `--int` is a whole number, 0 to 4294967295, and `+0` is not
        \\  = help: write one in its place, `--int=<value>`
        \\
    ));

    try t.check(&.{ "values", "--size=-0" }, snap(@src(),
        \\status: 1
        \\stderr:
        \\error[argument_value]: `--size`: expected a size, but found: `-0`
        \\  = help: write it as `--size=<value>`
        \\
    ));

    try t.check(&.{ "values", "--size=+0" }, snap(@src(),
        \\status: 1
        \\stderr:
        \\error[argument_value]: `--size`: expected a size, but found: `+0`
        \\  = help: write it as `--size=<value>`
        \\
    ));

    try t.check(&.{ "values", "--size=_1000KiB" }, snap(@src(),
        \\status: 1
        \\stderr:
        \\error[argument_value]: `--size`: expected a size, but found: `_1000KiB`
        \\  = help: write it as `--size=<value>`
        \\
    ));

    try t.check(&.{ "values", "--size=1000_KiB" }, snap(@src(),
        \\status: 1
        \\stderr:
        \\error[argument_value]: `--size`: expected a size, but found: `1000_KiB`
        \\  = help: write it as `--size=<value>`
        \\
    ));

    try t.check(&.{ "values", "--size=1_000KiB" }, snap(@src(),
        \\stdout:
        \\int: 0
        \\size: 1024000
        \\boolean: false
        \\path: not-set
        \\optional: null
        \\choice: marlowe
        \\
    ));

    try t.check(&.{ "values", "--size=3MiB" }, snap(@src(),
        \\stdout:
        \\int: 0
        \\size: 3145728
        \\boolean: false
        \\path: not-set
        \\optional: null
        \\choice: marlowe
        \\
    ));

    try t.check(&.{ "values", "--size=44444444444444444444" }, snap(@src(),
        \\status: 1
        \\stderr:
        \\error[argument_value]: `--size`: value exceeds 64-bit unsigned integer: `44444444444444444444`
        \\  = help: write it as `--size=<value>`
        \\
    ));

    try t.check(&.{ "values", "--size=100000000000000000" }, snap(@src(),
        \\stdout:
        \\int: 0
        \\size: 100000000000000000
        \\boolean: false
        \\path: not-set
        \\optional: null
        \\choice: marlowe
        \\
    ));

    try t.check(&.{ "values", "--size=99999999tib" }, snap(@src(),
        \\status: 1
        \\stderr:
        \\error[argument_value]: `--size`: size in bytes exceeds 64-bit unsigned integer: `99999999tib`
        \\  = help: write it as `--size=<value>`
        \\
    ));

    try t.check(&.{ "values", "--size=3bogus" }, snap(@src(),
        \\status: 1
        \\stderr:
        \\error[argument_value]: `--size`: invalid unit in size, needed KiB, MiB, GiB or TiB: `3bogus`
        \\  = help: write it as `--size=<value>`
        \\
    ));

    try t.check(&.{ "values", "--size=MiB" }, snap(@src(),
        \\status: 1
        \\stderr:
        \\error[argument_value]: `--size`: expected a size, but found: `MiB`
        \\  = help: write it as `--size=<value>`
        \\
    ));

    try t.check(&.{ "values", "--path=" }, snap(@src(),
        \\status: 1
        \\stderr:
        \\error[argument_empty]: `--path=` has no value
        \\  = help: write `--path=<value>`; a variable that is not set gives nothing
        \\
    ));

    try t.check(&.{ "values", "--optional=" }, snap(@src(),
        \\status: 1
        \\stderr:
        \\error[argument_empty]: `--optional=` has no value
        \\  = help: write `--optional=<value>`; a variable that is not set gives nothing
        \\
    ));

    try t.check(&.{ "values", "--choice=molière" }, snap(@src(),
        \\status: 1
        \\stderr:
        \\error[argument_value]: `--choice` is marlowe or shakespeare, and `molière` is none of them
        \\  = help: write one of them in its place
        \\
    ));

    try t.check(&.{"subcommand"}, snap(@src(),
        \\status: 1
        \\stderr:
        \\error[command_missing]: no command is given
        \\  = help: the commands are c1 and c2
        \\
    ));
    try t.check(&.{ "subcommand", "c1", "--a" }, snap(@src(),
        \\stdout:
        \\c1.a: true
        \\
    ));
    try t.check(&.{ "subcommand", "c2", "--b" }, snap(@src(),
        \\stdout:
        \\c2.b: true
        \\
    ));
    try t.check(&.{ "subcommand", "c1", "--b" }, snap(@src(),
        \\status: 1
        \\stderr:
        \\error[argument_unknown]: `subcommand c1` does not take `--b`
        \\  = help: write `--a`
        \\
    ));
    try t.check(&.{ "subcommand", "c2", "--a" }, snap(@src(),
        \\status: 1
        \\stderr:
        \\error[argument_unknown]: `subcommand c2` does not take `--a`
        \\  = help: write `--b`
        \\
    ));
    try t.check(&.{ "subcommand", "--help" }, snap(@src(),
        \\stdout:
        \\subcommand help
        \\
    ));
    try t.check(&.{ "subcommand", "-h" }, snap(@src(),
        \\stdout:
        \\subcommand help
        \\
    ));

    try t.check(&.{"extended"}, snap(@src(),
        \\stdout:
        \\flag: false
        \\
    ));
    try t.check(&.{ "extended", "--" }, snap(@src(),
        \\stdout:
        \\flag: false
        \\
    ));
    try t.check(&.{ "extended", "--flag", "--" }, snap(@src(),
        \\stdout:
        \\flag: true
        \\
    ));
    try t.check(&.{ "extended", "a" }, snap(@src(),
        \\status: 1
        \\stderr:
        \\error[argument_unknown]: `extended` does not take `a`
        \\  = help: what is passed on comes after `--`: write `-- a`
        \\
    ));
    try t.check(&.{ "extended", "--", "a" }, snap(@src(),
        \\stdout:
        \\flag: false
        \\arg: a
        \\
    ));
    try t.check(&.{ "extended", "--flag", "--", "a" }, snap(@src(),
        \\stdout:
        \\flag: true
        \\arg: a
        \\
    ));
    try t.check(&.{ "extended", "--", "a", "b" }, snap(@src(),
        \\stdout:
        \\flag: false
        \\arg: a
        \\arg: b
        \\
    ));
    try t.check(&.{ "extended", "--flag", "--", "a", "b" }, snap(@src(),
        \\stdout:
        \\flag: true
        \\arg: a
        \\arg: b
        \\
    ));
}
