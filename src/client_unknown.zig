//! The mistakes of a page's code that a browser passes over: an event no
//! browser has (`onclik="..."`), whose handler never runs, and a call of
//! a function nothing defines (`onclick="svae()"`, or in a signals
//! script), which throws in the console and does nothing on the page.
//!
//! A refusal here stops a build, so it is made only where the build has
//! read all that could make it wrong, and otherwise nothing is said. A
//! project that writes a handler sends its pages with `script-src 'self'`
//! (`client_wire.policy_header`): what runs in them is the client code
//! the build compiles, the files of `assets/`, and a script of the site's
//! own address that something before the server answers. So:
//!
//! - A page with a `<script src>` that is no file of `assets/` leaves
//!   both unsaid (`scripts_known`).
//! - A name that stands anywhere in a file of `assets/` may be defined
//!   there, in any of the ways JavaScript has. So may one that client
//!   code names other than to call it: `window.save = ...`, `{ save }`,
//!   `"save"`, `typeof save`.
//! - A script may send an event of its own, by any name. Where anything
//!   of the project says `dispatchEvent`, no event is refused; and
//!   elsewhere only one that is a slip of a browser's own, as a browser
//!   may get events that this list does not have.
//! - A page may make a name for all its scripts by putting a value into it
//!   (`last = this.value`). Refused is a name that nothing declares and
//!   nothing says again, in client code or in a file of `assets/`: the
//!   value goes where nobody looks, whatever was meant.
//! - A browser may get a function too. `window.name()` is not looked at,
//!   and the help says so.

const std = @import("std");
const assert = std.debug.assert;

const diagnostic = @import("build_diagnostic.zig");
const js = @import("client_js.zig");
const mistakes = @import("annotation_mistakes.zig");

const Span = diagnostic.Span;

/// A handler's event, a function client code calls or a name it puts a
/// value into, that may be none.
pub const Found = struct { name: []const u8, file: u16, span: Span };

/// What the project's client code says, gathered piece by piece.
pub const Unknowns = struct {
    /// Each bare call in client code of a name nothing in its file is.
    calls: std.ArrayListUnmanaged(Found) = .{},
    /// Each handler's event that no browser has.
    events: std.ArrayListUnmanaged(Found) = .{},
    /// Each name client code puts a value into that is no signal of its
    /// file's.
    assigned: std.ArrayListUnmanaged(Found) = .{},
    /// Every name client code says, but where it puts a value into it.
    read: std.StringHashMapUnmanaged(void) = .{},
    /// The names client code says other than to call or declare them.
    named: std.StringHashMapUnmanaged(void) = .{},
    /// The strings of client code, whole.
    strings: std.ArrayListUnmanaged([]const u8) = .{},

    /// What a piece says, whatever it is: a signals script's code, a
    /// handler, a `{{ }}` or the code of a `page.run`.
    pub fn piece_read(
        unknowns: *Unknowns,
        arena: std.mem.Allocator,
        tree: *const js.Tree,
    ) !void {
        const passed = try arena.alloc(bool, tree.nodes.len);
        @memset(passed, false);
        for (tree.nodes, 0..) |node, index| switch (node.kind) {
            .call_expression => if (callee_of(tree, @intCast(index))) |callee| {
                passed[callee] = true;
            },
            // Of a signals script: a function of its file's pages, and
            // never the window's.
            .function_declaration => if (tree.field_child(@intCast(index), .name)) |name| {
                passed[name] = true;
            },
            else => {},
        };
        const given = try arena.alloc(bool, tree.nodes.len);
        @memset(given, false);
        for (tree.nodes, 0..) |_, index| {
            if (assigned_of(tree, @intCast(index))) |name| given[name] = true;
        }
        for (tree.nodes, passed, given, 0..) |node, pass, gives, index| switch (node.kind) {
            .identifier,
            .property_identifier,
            .shorthand_property_identifier,
            .shorthand_property_identifier_pattern,
            => {
                const name = tree.text(@intCast(index));
                if (!pass) try unknowns.named.put(arena, name, {});
                if (!gives) try unknowns.read.put(arena, name, {});
            },
            .string, .template_string => {
                try unknowns.strings.append(arena, tree.text(@intCast(index)));
            },
            else => {},
        };
    }

    /// Whether client code may define `name`, or asks whether it is there.
    pub fn may_define(unknowns: *const Unknowns, name: []const u8) bool {
        if (unknowns.named.contains(name)) return true;
        for (unknowns.strings.items) |string| if (word_in(string, name)) return true;
        return false;
    }

    /// Whether client code says `name` other than to put a value into it,
    /// or declares it.
    pub fn may_read(unknowns: *const Unknowns, name: []const u8) bool {
        if (unknowns.read.contains(name)) return true;
        for (unknowns.strings.items) |string| if (word_in(string, name)) return true;
        return false;
    }
};

/// The bare name node `at` puts a value into, by its node: `n` of
/// `n = 1`, `n += 1` and `n++`.
pub fn assigned_of(tree: *const js.Tree, at: u32) ?u32 {
    const target = switch (tree.node(at).kind) {
        .assignment_expression, .augmented_assignment_expression => tree.field_child(at, .left),
        .update_expression => tree.field_child(at, .argument),
        else => null,
    } orelse return null;
    const name = js.unparenthesized(tree, target);
    return if (tree.node(name).kind == .identifier) name else null;
}

/// The bare name `call` calls, `save` of `save(1)`, by its node.
pub fn callee_of(tree: *const js.Tree, call: u32) ?u32 {
    assert(tree.node(call).kind == .call_expression);
    const function = tree.field_child(call, .function) orelse return null;
    return if (tree.node(function).kind == .identifier) function else null;
}

/// Whether node `at` is inside a `try`: what it throws may be meant.
pub fn in_try(tree: *const js.Tree, at: u32) bool {
    const inner = tree.node(at);
    for (tree.nodes, 0..) |node, index| {
        if (node.kind != .other) continue;
        if (node.start > inner.start or node.end < inner.end) continue;
        const text = tree.text(@intCast(index));
        if (!std.mem.startsWith(u8, text, "try")) continue;
        if (text.len > "try".len and !name_char(text["try".len])) return true;
    }
    return false;
}

/// Whether `text` has `word` as a whole name.
pub fn word_in(text: []const u8, word: []const u8) bool {
    assert(word.len > 0);
    var from: usize = 0;
    while (std.mem.indexOfPos(u8, text, from, word)) |at| {
        const end = at + word.len;
        const begins = at == 0 or !name_char(text[at - 1]);
        if (begins and (end == text.len or !name_char(text[end]))) return true;
        from = at + 1;
    }
    return false;
}

fn name_char(char: u8) bool {
    return std.ascii.isAlphanumeric(char) or char == '_' or char == '$' or char >= 0x80;
}

/// The browser's event that `event` is a slip of, when it is none itself.
pub fn event_meant(event: []const u8) ?[]const u8 {
    if (events.has(event)) return null;
    var nearest: usize = std.math.maxInt(usize);
    var meant: ?[]const u8 = null;
    for (events.keys()) |known| {
        const away = mistakes.name_distance(event, known) orelse continue;
        if (away >= nearest) continue;
        nearest = away;
        meant = known;
    }
    return meant;
}

/// Whether a page may call `name` as it stands: the browser's, or the
/// engine's (`pack`).
pub fn function_known(name: []const u8) bool {
    // `String(n)`, `BigInt(n)`: the browser has over a thousand names
    // that begin so.
    if (std.ascii.isUpper(name[0])) return true;
    return functions.has(name);
}

/// Whether a value put into `name` may do something though no code says
/// the name again: the window has it (`location = "/"`, `onresize = f`).
pub fn window_takes(name: []const u8) bool {
    return std.mem.startsWith(u8, name, "on") or window_names.has(name) or function_known(name);
}

fn set_of(comptime text: []const u8) type {
    @setEvalBranchQuota(1_000_000);
    var count: usize = 0;
    var counted = std.mem.tokenizeAny(u8, text, " \n");
    while (counted.next()) |_| count += 1;
    var entries: [count]struct { []const u8, void } = undefined;
    var words = std.mem.tokenizeAny(u8, text, " \n");
    for (&entries) |*entry| entry.* = .{ words.next().?, {} };
    const map = std.StaticStringMap(void).initComptime(entries);
    return struct {
        pub fn has(name: []const u8) bool {
            return map.has(name);
        }
        pub fn keys() []const []const u8 {
            return map.keys();
        }
    };
}

/// Every event an `on...` attribute or property of a browser is named
/// for: HTML's, the DOM's, CSS's, SVG's and the window's, those of one
/// browser too, and those that only `addEventListener` takes, as the
/// engine listens by it.
const events = set_of(
    \\abort activate addsourcebuffer addtrack afterprint afterscriptexecute animationcancel
    \\animationend animationiteration animationstart appinstalled audioprocess auxclick
    \\beforecopy beforecut beforeinput beforeinstallprompt beforematch beforepaste beforeprint
    \\beforescriptexecute beforetoggle beforeunload beforexrselect begin blocked blur bounce
    \\boundary bufferedamountlow cancel canplay canplaythrough change characterboundsupdate
    \\chargingchange click close closing command compassneedscalibration complete compositionend
    \\compositionstart compositionupdate connect connecting connectionstatechange
    \\contentvisibilityautostatechange contextlost contextmenu contextrestored controllerchange
    \\copy cuechange currententrychange cut dataavailable datachannel dblclick dequeue
    \\devicechange devicelight devicemotion deviceorientation deviceorientationabsolute
    \\deviceproximity dischargingtimechange disconnect dismiss dispose drag dragend dragenter
    \\dragexit dragleave dragover dragstart drop durationchange emptied encrypted end ended
    \\enter enterpictureinpicture error exit fencedtreeclick finish focus focusin focusout
    \\formdata freeze fullscreenchange fullscreenerror gamepadconnected gamepaddisconnected
    \\gatheringstatechange gesturechange gestureend gesturestart gotpointercapture hashchange
    \\hide icecandidate icecandidateerror iceconnectionstatechange icegatheringstatechange input
    \\inputsourceschange interest invalid keydown keypress keystatuseschange keyup
    \\languagechange leave leavepictureinpicture levelchange load loadeddata loadedmetadata
    \\loadend loading loadingdone loadingerror loadstart loseinterest lostpointercapture mark
    \\message messageerror midimessage mousedown mouseenter mouseleave mousemove mouseout
    \\mouseover mouseup mousewheel mozfullscreenchange mozfullscreenerror mute navigate
    \\navigateerror navigatesuccess negotiationneeded offline online open orientationchange
    \\overscroll pagehide pagereveal pageshow pageswap paint paste pause pausing
    \\payerdetailchange paymentmethodchange play playing pointercancel pointerdown pointerenter
    \\pointerleave pointerlockchange pointerlockerror pointermove pointerout pointerover
    \\pointerrawupdate pointerup popstate prerenderingchange processorerror progress
    \\promptaction promptdismiss ratechange readystatechange rejectionhandled release remove
    \\removesourcebuffer removetrack repeat reset resize resourcetimingbufferfull result resume
    \\scroll scrollend scrollsnapchange scrollsnapchanging search securitypolicyviolation seeked
    \\seeking select selectedcandidatepairchange selectionchange selectstart
    \\shippingaddresschange shippingoptionchange show signalingstatechange slotchange
    \\sourceclose sourceended sourceopen stalled start statechange stop storage submit success
    \\suspend textinput textupdate timeout timeupdate toggle toggled tonechange touchcancel
    \\touchend touchforcechange touchmove touchstart track transitioncancel transitionend
    \\transitionrun transitionstart unhandledrejection unload unmute update updateend
    \\updatefound updatestart upgradeneeded userproximity validationstatuschange versionchange
    \\visibilitychange voiceschanged volumechange vrdisplayactivate vrdisplayblur
    \\vrdisplayconnect vrdisplaydeactivate vrdisplaydisconnect vrdisplayfocus
    \\vrdisplaypresentchange waiting waitingforkey webkitanimationend webkitanimationiteration
    \\webkitanimationstart webkitbeginfullscreen webkitcurrentplaybacktargetiswirelesschanged
    \\webkitendfullscreen webkitfullscreenchange webkitfullscreenerror webkitmouseforcechanged
    \\webkitmouseforcedown webkitmouseforceup webkitmouseforcewillbegin webkitneedkey
    \\webkitplaybacktargetavailabilitychanged webkitpresentationmodechanged webkitspeechchange
    \\webkittransitionend wheel written zoom
);

/// The functions of a browser's window that begin with a small letter,
/// one browser's too, what is there from before, and the engine's `genId`
/// and `pack`.
const functions = set_of(
    \\addEventListener alert atob back blur btoa cancelAnimationFrame cancelIdleCallback
    \\captureEvents clearImmediate clearInterval clearTimeout close confirm createImageBitmap
    \\createWindow decodeURI decodeURIComponent dispatchEvent dump encodeURI encodeURIComponent
    \\escape eval fetch fetchLater find focus forward genId getComputedStyle getDefaultComputedStyle
    \\getDigitalGoodsService getMatchedCSSRules getScreenDetails getSelection hasOwnProperty
    \\home importScripts isFinite isNaN isPrototypeOf matchMedia moveBy moveTo navigate open
    \\openDatabase openDialog pack parseFloat parseInt postMessage print prompt
    \\propertyIsEnumerable queryLocalFonts queueMicrotask releaseEvents removeEventListener
    \\reportError requestAnimationFrame requestFileSystem requestIdleCallback requestResize
    \\resizeBy resizeTo restore routeEvent scroll scrollBy scrollByLines scrollByPages
    \\scrollTo setImmediate setInterval setResizable setTimeout showDirectoryPicker
    \\showModalDialog showOpenFilePicker showSaveFilePicker sizeToContent stop structuredClone
    \\toLocaleString toString unescape uneval updateCommands valueOf webkitCancelAnimationFrame
    \\webkitCancelRequestAnimationFrame webkitConvertPointFromNodeToPage
    \\webkitConvertPointFromPageToNode webkitRequestAnimationFrame webkitRequestFileSystem
    \\webkitResolveLocalFileSystemURL when
);

/// The names of a browser's window that begin with a small letter and are
/// no function of it.
const window_names = set_of(
    \\applicationCache caches chrome clientInformation closed controllers cookieStore credentialless
    \\crossOriginIsolated crypto customElements defaultStatus defaultstatus devicePixelRatio
    \\document documentPictureInPicture event external frameElement frames fullScreen globalThis
    \\history indexedDB innerHeight innerWidth isSecureContext launchQueue length localStorage
    \\location locationbar menubar mozInnerScreenX mozInnerScreenY name navigation navigator
    \\offscreenBuffering opener origin originAgentCluster outerHeight outerWidth pageXOffset
    \\pageYOffset parent performance personalbar scheduler screen screenLeft screenTop screenX
    \\screenY scrollMaxX scrollMaxY scrollX scrollY scrollbars self sessionStorage
    \\sharedStorage sidebar speechSynthesis status statusbar styleMedia toolbar top trustedTypes
    \\viewport visualViewport window
);

// =====================================================================
// Tests
// =====================================================================

const testing = std.testing;

test "client unknown: a slip of a browser's event has the one it means, and no other word" {
    const slips = [_][2][]const u8{
        .{ "clik", "click" },         .{ "clcik", "click" },      .{ "cilck", "click" },
        .{ "onclick", "" },           .{ "chnage", "change" },    .{ "imput", "input" },
        .{ "sumbit", "submit" },      .{ "submitt", "submit" },   .{ "keydwon", "keydown" },
        .{ "mousover", "mouseover" }, .{ "dblclik", "dblclick" },
        // A name of somebody's own.
        .{ "save", "" },
        .{ "press", "" },             .{ "cartadded", "" },       .{ "tick", "" },
        .{ "check", "" },
    };
    for (slips) |slip| {
        errdefer std.debug.print("{s}\n", .{slip[0]});
        const meant = event_meant(slip[0]);
        if (slip[1].len == 0) {
            try testing.expectEqual(null, meant);
        } else {
            try testing.expectEqualStrings(slip[1], meant.?);
        }
    }
    // None of the browser's own is a slip of another of them.
    for (events.keys()) |event| try testing.expectEqual(null, event_meant(event));
}

test "client unknown: a whole name in a text" {
    try testing.expect(word_in("window.save = 1", "save"));
    try testing.expect(word_in("save", "save"));
    try testing.expect(word_in("saved; save", "save"));
    for ([_][]const u8{ "", "saved", "$save", "autosave", "save_all", "Save" }) |text| {
        try testing.expect(!word_in(text, "save"));
    }
}
