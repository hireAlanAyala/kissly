"""Builds the whole of kissly.dev, the folder site/out, from its sources:

  site/landing/*              -> out/            the home page, as it is
  site/docs/*.md, recipes/,   -> out/docs/index.html, kissly-docs.md (the same
  essays/, snippets/,            sections as Markdown) and llms.txt
  template.html
  docs/guide/reference-*.md   -> the Reference sections of the same page
  site/install.sh             -> out/install     kissly.dev/install, the script
                                 of the newest release, as that release has it.
                                 Not there before the first one: then neither is
                                 the address (docs/internal/decision-install.md)

Run: python3 site/build.py, with the packages of site/requirements.txt
(pip install --require-hashes -r site/requirements.txt). The same sources
give the same bytes: nothing of the date, the machine or the order of a
directory goes into a file. site/out is not committed; .github/workflows/
site.yml builds it and deploys it. The reference pages are written from the
code by `./zig/zig build reference` and committed; CI checks they are fresh.
A source that is missing (a section, a snippet) stops the build."""
import html, os, re, shutil
import markdown

SITE = os.path.dirname(os.path.abspath(__file__))
HERE = os.path.join(SITE, "docs")
LANDING = os.path.join(SITE, "landing")
GUIDE = os.path.join(os.path.dirname(SITE), "docs", "guide")
SITE_OUT = os.path.join(SITE, "out")
OUT = os.path.join(SITE_OUT, "docs")

def read(path):
    with open(path, encoding="utf-8", newline="") as f:
        return f.read()
def write(path, text):
    with open(path, "w", encoding="utf-8", newline="") as f:
        f.write(text)
# The essays by subject (owner, 2026-12-31): a drop-down each in the menu,
# a heading each on the essays' page, which is written here and is no file.
# A subject has three essays or more; one past seven or so is split.
ESSAYS = [("Correctness", ['essays/does-it-work.md', 'essays/prod-is-untested.md', 'essays/safe-database-unsafe-server.md', 'essays/determinism.md', 'essays/check-it-again.md']),
          ("Clear code", ['essays/hidden-control-flow.md', 'essays/implicit-code.md', 'essays/explicitness-is-about-control.md']),
          ("The client", ['essays/two-copies-of-the-truth.md', 'essays/client-state-sucks.md', 'essays/the-best-ui-developer.md']),
          ("Philosophy", ['essays/the-linux-way.md', 'essays/primitives.md', 'essays/responsibility.md', 'essays/agents-should-decide-less.md'])]
ESSAYS_PAGE = "essays.md"
GROUPS = [("Fast track", ['01-why-kissly.md', '02-actions.md', 'the-page.md', '03-constraints.md', '04-any-language.md', '05-a-bug-played-back.md', '06-fast-and-checked.md', '07-what-kissly-promises.md']),
          ("Deep dive", ['08-software-that-cant-fail.md', '09-testing.md', '10-workers.md', 'small-workers.md', '11-crons.md', '12-limits.md', '13-dev-tools-and-the-cli.md', '14-credits.md']),
          ("Recipes", ['recipes/one-source-of-truth.md', 'recipes/chaining-actions.md', 'recipes/ask-dont-trust.md', 'recipes/keep-old-promises.md']),
          ("Essays", [ESSAYS_PAGE] + [f for _, fs in ESSAYS for f in fs]),
          # Written from the code, not by hand: see the top of this file.
          ("Reference", [os.path.join(GUIDE, 'reference-cli.md'), os.path.join(GUIDE, 'reference-limits.md')])]
SECTIONS = [f for _, fs in GROUPS for f in fs]

def section_id(f):
    return re.sub(r"^\d+-|\.md$", "", os.path.basename(f))
def source_read(f):
    if f != ESSAYS_PAGE:
        return read(os.path.join(HERE, f)).strip() + "\n"
    lines = ["# Essays"]
    for subject, fs in ESSAYS:
        lines += ["", f"## {subject}", ""]
        lines += [f"- [{source_read(e).splitlines()[0][2:]}](#{section_id(e)})" for e in fs]
    return "\n".join(lines) + "\n"
mds = [source_read(f) for f in SECTIONS]
# Every essay is signed (owner, 2026-12-31): here, so that a new one is too.
ESSAY_AUTHOR = "Alan Marks"
def signed(f, text, name, source):
    # The name comes after the essay's last word, and before its sources.
    if not f.startswith("essays/"):
        return text
    at = text.find(source)
    return text + name if at < 0 else text[:at] + name + text[at:]
parts, links = [], []
for f, md in zip(SECTIONS, mds):
    sid = section_id(f)
    title = md.splitlines()[0][2:]
    links.append(f'<li><a href="#{sid}">{html.escape(title)}</a></li>')
    body = markdown.markdown(md, extensions=["tables", "fenced_code", "codehilite", "admonition"], extension_configs={"codehilite": {"guess_lang": False}})
    body = signed(f, body, f'<p class="signed">{ESSAY_AUTHOR}</p>', "<p>Source: ")
    parts.append(f'<section id="{sid}" data-title="{html.escape(title)}">{body}</section>')

from pygments.formatters import HtmlFormatter
css = (HtmlFormatter(style="friendly").get_style_defs(".codehilite") + "\n@media (prefers-color-scheme: dark){" + HtmlFormatter(style="github-dark").get_style_defs(".codehilite") + "}")
PILLS = {"// match POST /todos": "Generates the URL for this route", "// match DELETE /todos/:id": "Generates the URL for this route"}
_seen = set()
def pills(h):
    # each label shows once, on its first line in the whole docs
    for code, label in PILLS.items():
        tag = f'<span class="c1">{code}</span>'
        if label not in _seen and tag in h:
            h = h.replace(tag, f'<span class="c1 pill" data-pill="{html.escape(label)}">{code}</span>', 1)
            _seen.add(label)
    return h
from pygments import highlight
from pygments.lexers import get_lexer_by_name
LANGS = [("rust", "Rust", "rs"), ("typescript", "TypeScript", "ts"), ("go", "Go", "go"), ("python", "Python", "py"), ("c", "C", "c")]
def langs(m):
    name = m.group(1)
    opts = "".join(f'<option value="{k}">{label}</option>' for k, label, _ in LANGS)
    blocks = "".join(
        f'<div class="lang-code" data-lang="{k}"{"" if i == 0 else " hidden"}>'
        + highlight(read(os.path.join(HERE, "snippets", name, f"{k}.{ext}")).expandtabs(4), get_lexer_by_name(k), HtmlFormatter(cssclass="codehilite"))
        + "</div>" for i, (k, _, ext) in enumerate(LANGS))
    return f'<div class="lang-pick"><label>Language <select class="lang-select">{opts}</select></label>{blocks}</div>'
parts = [re.sub(r"<!--LANGS (\w+)-->", langs, p) for p in parts]
parts = [pills(p) for p in parts]
def nav_list(fs):
    return '<ol>' + "".join(links[SECTIONS.index(f)] for f in fs) + '</ol>'
nav = ""
for g, fs in GROUPS:
    if g == "Essays":
        nav += f'<p><a href="#{section_id(ESSAYS_PAGE)}">{html.escape(g)}</a></p>'
        nav += "".join(f'<details><summary>{html.escape(subject)}</summary>{nav_list(es)}</details>' for subject, es in ESSAYS)
    else:
        nav += f'<p>{html.escape(g)}</p>' + nav_list(fs)
page = (read(os.path.join(HERE, "template.html"))
        .replace("{{LINKS}}", nav)
        .replace("{{SECTIONS}}", "\n".join(parts))
        .replace("{{CODECSS}}", css))
# Built whole each time, so a file whose source has gone does not stay.
if os.path.islink(SITE_OUT):
    raise SystemExit("site/out is a link: not removed, nothing built")
if os.path.isdir(SITE_OUT):
    shutil.rmtree(SITE_OUT)
os.makedirs(OUT)
landing = sorted(os.listdir(LANDING))
if "index.html" not in landing:
    raise SystemExit("site/landing/index.html is missing")
for name in landing:
    if name == "docs" or not os.path.isfile(os.path.join(LANDING, name)):
        raise SystemExit(f"site/landing/{name}: only files, and docs/ is the docs page's")
    with open(os.path.join(LANDING, name), "rb") as source, open(os.path.join(SITE_OUT, name), "wb") as target:
        target.write(source.read())
write(os.path.join(OUT, "index.html"), page)
install = os.path.join(SITE, "install.sh")
if os.path.exists(install):
    script = read(install)
    # The file of a release, not the one a release is made from.
    if not script.startswith("#!/bin/sh\n") or re.search(r"^\w+=@", script, re.M):
        raise SystemExit("site/install.sh is not a release's: gh release download <tag> -p install.sh")
    write(os.path.join(SITE_OUT, "install"), script)
    # A browser shows it, for whoever reads it first: a name without an
    # ending is downloaded otherwise.
    write(os.path.join(SITE_OUT, "_headers"),
        "/install\n  Content-Type: text/plain; charset=utf-8\n")
def demote(md):
    # one '# Title' per Markdown file (repo tidy rule): pages become '## ...'
    out, fenced = [], False
    for line in md.splitlines():
        if line.startswith("```"):
            fenced = not fenced
        out.append("#" + line if not fenced and line.startswith("#") else line)
    return "\n".join(out) + "\n"
def langs_md(m):
    name = m.group(1)
    return "\n\n".join(f"**{label}**\n\n```{k}\n" + read(os.path.join(HERE, "snippets", name, f"{k}.{ext}")).rstrip() + "\n```" for k, label, ext in LANGS)
write(os.path.join(OUT, "kissly-docs.md"), re.sub(r"<!--LANGS (\w+)-->", langs_md,
    "# Kissly docs\n\n" + "\n".join(signed(f, demote(md) + "\n", f"*{ESSAY_AUTHOR}*\n\n", "Source: ").rstrip() + "\n" for f, md in zip(SECTIONS, mds))))
write(os.path.join(OUT, "llms.txt"),
    "# Kissly docs\n\n- [Kissly docs](kissly-docs.md): " +
    ", ".join(md.splitlines()[0][2:] for md in mds) + "\n")
print("built site/out:", len(landing), "home page files,", len(mds), "docs sections")
