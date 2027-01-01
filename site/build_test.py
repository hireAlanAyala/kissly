"""Tests the site build.py makes: every address of before the languages
(addresses_old.txt) leads to its text, every link of the site leads
somewhere, a second language is only its pages and its snippets, and what is
missing is named. Run: python3 site/build_test.py

`--at=<url>` asks a server that has the built site, instead of the files, for
the addresses of before: the host's own program on this machine
(`npx wrangler pages dev site/out`), or the site.

The host's rules, as its documentation has them (developers.cloudflare.com/
pages/configuration, `redirects` and `serving-pages`): a line of _redirects
comes before a file; /actions is actions.html; the `#` part is never sent, and
the browser keeps it over a redirect."""
import contextlib, glob, io, os, re, shutil, sys, tempfile, urllib.error, urllib.parse, urllib.request
import build

OLD = os.path.join(build.SITE, "addresses_old.txt")
REDIRECTS_MAX = 2000  # the host's, of those without a `*`

class Files:
    """A built site, answered by the host's rules."""
    def __init__(self, out):
        self.out = out
        lines = [line.split() for line in build.read(os.path.join(out, "_redirects")).splitlines()]
        assert len(lines) <= REDIRECTS_MAX
        assert all(code == "302" for _, _, code in lines), "a browser remembers the others"
        self.redirects = {old: new for old, new, _ in lines}
        assert len(self.redirects) == len(lines), "one address, two redirects"
    def get(self, path):
        for _ in range(3):
            if path not in self.redirects:
                break
            path = self.redirects[path]
        assert path not in self.redirects, f"{path}: redirects without end"
        for name in (path, path + ".html"):
            file = self.out + name
            if os.path.isfile(file) and not name.endswith(".html.html"):
                return path, build.read(file)
        return path, None

class Server:
    def __init__(self, url):
        self.url = url.rstrip("/")
    def get(self, path):
        try:
            with urllib.request.urlopen(self.url + path, timeout=20) as answer:
                return urllib.parse.urlsplit(answer.url).path, answer.read().decode()
        except urllib.error.HTTPError as error:
            return path, None

def has_id(text, name):
    return re.search(rf'\bid="{re.escape(name)}"', text) is not None

def old_addresses_check(site):
    old = [line for line in build.read(OLD).splitlines() if not line.startswith("#")]
    assert old and len(set(old)) == len(old)
    for whole in old:
        path, _, name = whole.partition("#")
        at, text = site.get(path)
        assert text, f"{whole}: nothing at {at}"
        if not name:
            continue
        assert has_id(text, name), f"{whole}: {at} has nothing of that name"
        if path == "/docs/":
            # The list of pages: its script goes on to the page, and a reader
            # with no script is at the line that links it.
            line = re.search(rf'<(?:li|p) id="{re.escape(name)}"><a href="([^"]+)"', text)
            assert line, f"{whole}: no line of the list"
            at, text = site.get(line.group(1))
            assert text and has_id(text, name), f"{whole}: {at} is not that page"
    return len(old)

def links_check(out):
    site, seen = Files(out), 0
    for file in sorted(glob.glob(os.path.join(out, "**", "*.html"), recursive=True)):
        text = build.read(file)
        for link in re.findall(r'(?:href|src)="([^"]*)"', text):
            seen += 1
            where = f"{os.path.relpath(file, out)}: {link}"
            if re.match(r"https?://", link):
                assert not link.startswith("https://kissly.dev"), f"{where}: a link of the site names no host"
                continue
            path, _, name = link.partition("#")
            # No page's address ends in `/`, so a relative link means another
            # page than the one its writer saw: refused.
            assert path == "" or path.startswith("/"), f"{where}: begin it with /"
            assert path not in site.redirects, f"{where}: an address of before"
            target = site.get(path)[1] if path else text
            assert target, f"{where}: leads nowhere"
            assert not name or has_id(target, name), f"{where}: no such name there"
        assert not re.search(r"\{\{[A-Z]+\}\}|<!--CODE", text), f"{file}: a part left unfilled"
    return seen

def names(out, lang):
    return sorted(os.listdir(os.path.join(out, lang, "docs")))

def tree(out):
    return {os.path.relpath(f, out): build.read(f) for f in sorted(glob.glob(os.path.join(out, "**"), recursive=True)) if os.path.isfile(f)}

def refused(what, *arguments):
    try:
        with contextlib.redirect_stdout(io.StringIO()):
            build.build(*arguments)
    except SystemExit as error:
        assert what in str(error), f"refused in other words: {error}"
        return
    raise AssertionError(f"not refused: {what}")

def second_language_test(folder):
    """Rust beside TypeScript, from a copy of the sources: what is added is
    files alone. Most of its snippets are kept in the repository."""
    site, out = os.path.join(folder, "site"), os.path.join(folder, "out")
    shutil.copytree(build.SITE, site, ignore=shutil.ignore_patterns("out", "__pycache__"))
    docs = os.path.join(site, "docs")
    both = (site, build.GUIDE, out, ["typescript", "rust"], "typescript")
    # What is missing is named, one after the other, and then nothing is.
    for snippet in sorted(glob.glob(os.path.join(docs, "snippets", "*"))):
        if not glob.glob(os.path.join(snippet, "rust.*")):
            name = os.path.basename(snippet)
            refused(f"snippets/{name}/rust.rs is missing", *both)
            build.write(os.path.join(snippet, "rust.rs"), f"fn {name}() {{}}\n")
    os.makedirs(os.path.join(docs, "rust", "recipes"))
    for recipe in dict(build.GROUPS)["Recipes"]:
        refused(f"site/docs/rust/{recipe}", *both)
        build.write(os.path.join(docs, "rust", recipe), build.read(os.path.join(docs, recipe)).replace("```ts", "```rust"))
    build.build(*both)

    assert sorted(f for f in os.listdir(out) if f.endswith(".html")) == ["404.html", "rust.html", "typescript.html"]
    assert names(out, "rust") == names(out, "typescript"), "a page has one name in every language"
    assert not set(names(out, "rust")) & set(os.listdir(os.path.join(out, "docs"))), "a shared page is kept once"
    page = {lang: build.read(os.path.join(out, lang, "docs", "actions.html")) for lang in ("rust", "typescript")}
    text = {lang: re.sub(r"<[^>]+>", "", p) for lang, p in page.items()}
    assert "pub fn route" in text["rust"] and "export function" not in text["rust"]
    assert "export function route" in text["typescript"] and "pub fn" not in text["typescript"]
    assert "src/shop.rs" in build.read(os.path.join(out, "rust.html"))
    assert 'id="language"' in page["rust"] and '"/rust/docs/constraints"' in page["rust"]
    assert '"/typescript/' not in page["rust"]
    assert Files(out).redirects["/"] == "/typescript"
    links_check(out)
    old_addresses_check(Files(out))

    # Opening on Rust moves `/`, and no other byte of the site.
    was, moved = tree(out), {"/": "/rust", "/index.html": "/rust"}
    before = Files(out).redirects
    build.build(*both[:4], "rust")
    now = tree(out)
    assert set(was) == set(now)
    assert [name for name in was if was[name] != now[name]] == ["_redirects"]
    assert Files(out).redirects == before | moved and before != before | moved
    assert Files(out).get("/")[1] == build.read(os.path.join(out, "rust.html"))
    links_check(out)
    old_addresses_check(Files(out))
    refused("`/` opens on rust, which is not published", *both[:3], ["typescript"], "rust")

    # A page on the wrong side of SHARED.
    path = os.path.join(docs, "01-why-kissly.md")
    was = build.read(path)
    build.write(path, was + "\n```ts\nconst a = 1;\n```\n")
    refused("01-why-kissly.md", *both)
    build.write(path, was + "\n[x](#no-such-page)\n")
    refused("no page is named #no-such-page", *both)
    build.write(path, was)
    path = os.path.join(docs, "11-crons.md")
    build.write(path, "# Crons\n\nNo code.\n")
    refused("11-crons.md: a page is in SHARED", *both)

def published_test(folder):
    out = os.path.join(folder, "published")
    build.build(build.SITE, build.GUIDE, out, build.LANGUAGES, build.LANGUAGE_OPENING)
    folders = sorted(f for f in os.listdir(out) if os.path.isdir(os.path.join(out, f)))
    assert folders == sorted(["docs", *build.LANGUAGES]), "only the languages that are published"
    if len(build.LANGUAGES) == 1:
        assert 'id="language"' not in build.read(os.path.join(out, "docs", "essays.html"))
    return old_addresses_check(Files(out)), links_check(out)

def main():
    if len(sys.argv) > 1:
        assert sys.argv[1].startswith("--at=") and len(sys.argv) == 2, "one option: --at=<url>"
        print(f"{old_addresses_check(Server(sys.argv[1][5:]))} addresses of before lead to their text at {sys.argv[1][5:]}")
        return
    with tempfile.TemporaryDirectory() as folder:
        old, links = published_test(folder)
        second_language_test(folder)
    print(f"site: {old} addresses of before lead to their text, {links} links lead somewhere, a second language is files alone")

if __name__ == "__main__":
    main()
