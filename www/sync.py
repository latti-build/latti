#!/usr/bin/env python3
"""Generate the site's content and design-system files from the repository.

The repository's own markdown is the source of truth.  This script mirrors it
into www/content/, adding the TOML front matter Zola needs:

- DESIGN.md is split at its `##` headings, one page per section, under
  content/design/.  Its preamble becomes the section's index page.
- PLAN.md becomes content/plan/_index.md.
- The package READMEs, and the few documents they lean on, become pages
  under content/packages/.

On the way in it rewrites relative markdown links into Zola's `@/...` form,
so that `zola build` fails loudly when a link goes stale; links to files the
site does not carry go to GitHub.  Every `§N` outside code becomes a link to
that section of the design, and a bold `**Decided**`, `**Proposed**` or
`**Open**` becomes the design system's decision label.

It also copies the vendored design system (design-system/) into static/ and
generates static/tokens.css from design-system/tokens.json.

Nothing here edits the repository's markdown.  Run it before `zola build` or
`zola serve`; what it writes is not checked in.
"""

import json
import re
import shutil
import sys
import unicodedata
from pathlib import Path

WWW = Path(__file__).resolve().parent
ROOT = WWW.parent
CONTENT = WWW / "content"
STATIC = WWW / "static"
DESIGN_SYSTEM = WWW / "design-system"

REPO_URL = "https://github.com/latti-build/latti"

# Generated content directories.  content/_index.md (the home page) is not
# generated; it is checked in.
GENERATED = ["design", "plan", "packages"]

# Repository documents carried as pages under content/packages/, in
# navigation order: (source, slug).  A link to any other file in the
# repository goes to GitHub.
PACKAGE_PAGES = [
    ("latti/README.md", "latti"),
    ("latti-engine/README.md", "latti-engine"),
    ("latti-parsing/README.md", "latti-parsing"),
    ("latti-parsing/GRAMMAR.md", "latti-parsing-grammar"),
    ("latti-parsing/EXACT.md", "latti-parsing-exact"),
    ("cabal-parsing-description/README.md", "cabal-parsing-description"),
    ("latti-hackage/README.md", "latti-hackage"),
    ("latti/test/projects/README.md", "latti-test-projects"),
    ("harness/README.md", "harness"),
]

# --- markdown structure ------------------------------------------------------

FENCE = re.compile(r"^\s*(```+|~~~+)")
HEADING = re.compile(r"^(#{1,6})\s+(.+?)\s*#*\s*$")


def chunks(md: str):
    """Split markdown into (is_code, text) chunks at fenced code blocks."""
    out, buf, fence = [], [], None
    for line in md.splitlines(keepends=True):
        m = FENCE.match(line)
        if fence is None and m:
            if buf:
                out.append((False, "".join(buf)))
            buf, fence = [line], m.group(1)[0] * 3
            continue
        buf.append(line)
        if fence is not None and line.strip().startswith(fence):
            out.append((True, "".join(buf)))
            buf, fence = [], None
    if buf:
        out.append((fence is not None, "".join(buf)))
    return out


def headings(md: str):
    """(level, text) of every heading outside fenced code, in order."""
    out = []
    for is_code, text in chunks(md):
        if is_code:
            continue
        for line in text.splitlines():
            m = HEADING.match(line)
            if m:
                out.append((len(m.group(1)), m.group(2)))
    return out


def split_title(md: str):
    """Take a leading level-1 heading as the title and drop it from the body.

    The templates render the title themselves.
    """
    m = re.match(r"\s*#\s+(.+?)\s*\n", md)
    if not m:
        return None, md
    return m.group(1), md[m.end():].lstrip("\n")


def shift_headings(md: str, by: int) -> str:
    """Raise every heading outside code by `by` levels (### -> ## for by=1)."""
    out = []
    for is_code, text in chunks(md):
        if not is_code:
            text = re.sub(
                r"^(#{2,6})(?=\s)",
                lambda m: "#" * max(1, len(m.group(1)) - by),
                text,
                flags=re.MULTILINE,
            )
        out.append(text)
    return "".join(out)


def plain_title(text: str) -> str:
    """A heading as plain text, for front matter: no backticks or emphasis."""
    return re.sub(r"[`*_]", "", re.sub(r"\[([^\]]*)\]\([^)]*\)", r"\1", text)).strip()


# --- anchors -----------------------------------------------------------------
#
# GitHub and Zola slugify headings differently: `## No `Distribution.Compat``
# is `#no-distributioncompat` on GitHub and `#no-distribution-compat` here.
# The documents are written to be read on GitHub, so translate the anchors on
# the way in rather than change them.

INLINE_LINK = re.compile(r"\[([^\]]*)\]\([^)]*\)")


def _plain(text: str) -> str:
    return re.sub(r"[`*_~]", "", INLINE_LINK.sub(r"\1", text)).strip()


def github_slug(text: str) -> str:
    t = _plain(text).lower()
    return re.sub(r"[^\w\- ]", "", t).replace(" ", "-")


def zola_slug(text: str) -> str:
    t = unicodedata.normalize("NFKD", _plain(text))
    t = t.encode("ascii", "ignore").decode().lower()
    return re.sub(r"[^a-z0-9]+", "-", t).strip("-")


def dedupe(seen: dict, slug: str) -> str:
    n = seen.get(slug, 0)
    seen[slug] = n + 1
    return slug if n == 0 else "%s-%d" % (slug, n)


# --- the site's pages ----------------------------------------------------------
#
# A Page is one file of content/: where it comes from in the repository, where
# it goes, and the anchors it answers to.  Building the whole list first lets
# every link be resolved against every page, including the split DESIGN.md.


class Page:
    def __init__(self, source: str, dest: str, title: str, body: str, front: dict):
        self.source = source  # repository path, for "view source" and links
        self.dest = dest  # path under content/
        self.title = title
        self.body = body
        self.front = front


def design_pages():
    """DESIGN.md, one page per `##` section, plus the preamble as index."""
    text = (ROOT / "DESIGN.md").read_text(encoding="utf-8")
    title, text = split_title(text)

    # Split at level-2 headings outside code.
    parts, current, head = [], [], None
    for is_code, chunk in chunks(text):
        if is_code:
            current.append(chunk)
            continue
        for line in chunk.splitlines(keepends=True):
            m = HEADING.match(line)
            if m and len(m.group(1)) == 2:
                parts.append((head, "".join(current)))
                current, head = [], m.group(2)
            else:
                current.append(line)
    parts.append((head, "".join(current)))

    pages = [
        Page(
            "DESIGN.md",
            "design/_index.md",
            title or "Lattice design",
            parts[0][1],
            {
                "sort_by": "weight",
                "template": "doc-section.html",
                "page_template": "doc-page.html",
                "weight": 1,
                "extra": {"kind": "Explanation", "blurb": "What Lattice is, and why: every decision with its status and date."},
            },
        )
    ]
    sections = {}  # section number -> dest
    for weight, (head, body) in enumerate(parts[1:], start=1):
        m = re.match(r"(\d+)\.\s+(.*)", head)
        number, name = (int(m.group(1)), m.group(2)) if m else (None, head)
        slug = zola_slug(name)
        dest = "design/%s.md" % slug
        if number is not None:
            sections[number] = dest
        front = {"weight": number if number is not None else (0 if weight == 1 else 99)}
        extra = {"kind": "Explanation"}
        if number is not None:
            extra["section"] = "§%d" % number
        front["extra"] = extra
        pages.append(Page("DESIGN.md", dest, plain_title(name), shift_headings(body, 1), front))
    return pages, sections


def plan_pages():
    text = (ROOT / "PLAN.md").read_text(encoding="utf-8")
    title, body = split_title(text)
    return [
        Page(
            "PLAN.md",
            "plan/_index.md",
            title or "Implementation plan",
            body,
            {
                "template": "doc-section.html",
                "weight": 2,
                "extra": {"kind": "Plan", "blurb": "What has to be built, in what order, and what already exists."},
            },
        )
    ]


def package_pages():
    pages = [
        Page(
            "README.md",
            "packages/_index.md",
            "Packages",
            "The packages in the repository, each with its README: what it is, "
            "what changed relative to the code it replaces, and measured answers "
            "to whether it is the same and whether it is faster.\n",
            {
                "sort_by": "weight",
                "template": "doc-section.html",
                "page_template": "doc-page.html",
                "weight": 3,
                "extra": {"kind": "Reference", "blurb": "The packages in the repository, each with its README."},
            },
        )
    ]
    for weight, (source, slug) in enumerate(PACKAGE_PAGES, start=1):
        title, body = split_title((ROOT / source).read_text(encoding="utf-8"))
        pages.append(
            Page(
                source,
                "packages/%s.md" % slug,
                plain_title(title or slug),
                body,
                {"weight": weight, "extra": {"kind": "Reference", "path": str(Path(source).parent)}},
            )
        )
    return pages


# --- rewriting -----------------------------------------------------------------


class Site:
    def __init__(self, pages, sections):
        self.pages = pages
        self.sections = sections
        # Repository path -> the page that carries it (the first, for DESIGN.md).
        self.by_source = {}
        for p in pages:
            self.by_source.setdefault(p.source, p)
        # (repository path, GitHub anchor) -> (dest, Zola anchor).  For DESIGN.md
        # GitHub numbers duplicates across the whole file and Zola per page.
        self.anchors = {}
        gh_seen = {}
        for p in pages:
            if p.source == "README.md" and p.dest.startswith("packages/"):
                continue
            zo_seen = {}
            if p.source == "DESIGN.md" and p.dest != "design/_index.md":
                # The page's own title was a heading in the original.
                gh = dedupe(gh_seen.setdefault(p.source, {}), github_slug(p.title))
                self.anchors.setdefault((p.source, gh), (p.dest, ""))
            for _, text in headings(p.body):
                gh = dedupe(gh_seen.setdefault(p.source, {}), github_slug(text))
                zo = dedupe(zo_seen, zola_slug(text))
                self.anchors.setdefault((p.source, gh), (p.dest, zo))

        # Section numbers -> (dest, anchor), per document that numbers its
        # sections.  DESIGN.md's are its pages; PLAN.md's are its `## N.`
        # headings; EXACT.md numbers its `##` headings in its contents list.
        self.numbered = {"DESIGN.md": {n: (d, "") for n, d in sections.items()}}
        for p in pages:
            if p.source == "PLAN.md":
                self.numbered["PLAN.md"] = {
                    int(m.group(1)): (p.dest, zola_slug(text))
                    for level, text in headings(p.body)
                    if level == 2 and (m := re.match(r"(\d+)\.", text))
                }
            if p.source == "latti-parsing/EXACT.md":
                h2 = [t for level, t in headings(p.body) if level == 2 and t != "Contents"]
                self.numbered["EXACT.md"] = {i: (p.dest, zola_slug(t)) for i, t in enumerate(h2, start=1)}

    def internal(self, dest: str, anchor: str = "") -> str:
        return "@/" + dest + ("#" + anchor if anchor else "")

    def link(self, target: str, page: Page) -> str:
        """Rewrite one link target found in `page`."""
        if "://" in target or target.startswith(("mailto:", "/", "@/")):
            return target
        path, _, anchor = target.partition("#")
        if not path:
            # An anchor in the same document.  For the split DESIGN.md it may
            # live on another page.
            hit = self.anchors.get((page.source, anchor))
            if hit:
                dest, zo = hit
                return "#" + zo if dest == page.dest else self.internal(dest, zo)
            return target

        resolved = (ROOT / Path(page.source).parent / path).resolve()
        try:
            rel = resolved.relative_to(ROOT).as_posix()
        except ValueError:
            return target  # outside the repository: leave it alone
        if rel in self.by_source and rel != "README.md":
            if anchor:
                hit = self.anchors.get((rel, anchor))
                if hit:
                    return self.internal(*hit)
            return self.internal(self.by_source[rel].dest, anchor)
        kind = "tree" if resolved.is_dir() else "blob"
        return "%s/%s/main/%s%s" % (REPO_URL, kind, rel, ("#" + anchor) if anchor else "")

    def section_link(self, number: int, page: Page, text: str, before: str) -> str:
        """Link a `§N`.  Which document it numbers: a file name right before
        it, else an override, else the default for the page's source."""
        m = re.search(r"\b(DESIGN|PLAN|EXACT)\.md`?\s*$", before)
        if m:
            doc = m.group(1) + ".md"
        else:
            doc = next(
                (d for src, tail, d in SECTION_OVERRIDES if src == page.source and before.endswith(tail)),
                SECTION_DEFAULT.get(page.source, "DESIGN.md"),
            )
        hit = self.numbered.get(doc, {}).get(number)
        if hit is None:
            return text
        dest, anchor = hit
        if dest == page.dest and not anchor:
            return text
        return "[%s](%s)" % (text, self.internal(dest, anchor))


# Which document a bare `§N` numbers, by the source it appears in.  Anything
# not listed means DESIGN.md.
SECTION_DEFAULT = {
    "latti-parsing/EXACT.md": "EXACT.md",
    "latti-parsing/README.md": "EXACT.md",
}

# Bare `§N` that do not mean the default, recognised by the text just before
# them: (source, text ending right before the §, document).  If the text
# changes the override stops matching and the default applies, so prefer
# writing the file name in the source (`PLAN.md` §3) to adding a line here.
SECTION_OVERRIDES = [
    ("PLAN.md", "being integrated into `latti/` (", "PLAN.md"),
    ("PLAN.md", "the order here is not the build order (see ", "PLAN.md"),
    ("PLAN.md", "added 2026-10-12, ", "EXACT.md"),
]


# One pass over prose.  Code spans, existing links, reference definitions and
# HTML tags are matched first so the rules after them never see their insides.
TOKEN = re.compile(
    r"(?P<code>(?P<ticks>`+)(?:.|\n)*?(?<!`)(?P=ticks)(?!`))"
    r"|(?P<link>(?P<bang>!?)\[(?P<ltext>[^\]]*)\]\((?P<ltarget>[^)\s]+)(?P<ltitle>\s+\"[^\"]*\")?\))"
    r"|(?P<refdef>^\[(?P<rlabel>[^\]]+)\]:[ \t]*(?P<rtarget>\S+))"
    r"|(?P<html><[A-Za-z/][^>\n]*>)"
    r"|(?P<status>\*\*(?P<sword>Decided|Proposed|Open)\b(?P<srest>[^*]*?)\*\*)"
    r"|(?P<section>§(?P<snum>\d+))",
    re.MULTILINE,
)


def decision(word: str, rest: str) -> str:
    out = '<span class="lt-decision" data-status="%s">%s</span>' % (word.lower(), word)
    m = re.match(r"\s*\(([^)]*)\)[.:]?\s*(.*)$", rest, re.DOTALL)
    if m:
        when, tail = m.group(1), m.group(2)
    else:
        when, tail = None, re.sub(r"^[.:]\s*", "", rest.strip())
    if when:
        out += ' <span class="lt-when">%s</span>' % when
    if tail:
        out += " **%s**" % tail
    return out


def rewrite(site: Site, page: Page) -> str:
    def prose(text: str) -> str:
        def sub(m):
            if m.group("code") or m.group("html"):
                return m.group(0)
            if m.group("link"):
                target = site.link(m.group("ltarget"), page)
                return "%s[%s](%s%s)" % (m.group("bang"), m.group("ltext"), target, m.group("ltitle") or "")
            if m.group("refdef"):
                return "[%s]: %s" % (m.group("rlabel"), site.link(m.group("rtarget"), page))
            if m.group("status"):
                return decision(m.group("sword"), m.group("srest"))
            before = re.sub(r"\s+", " ", text[max(0, m.start() - 60):m.start()])
            return site.section_link(int(m.group("snum")), page, m.group(0), before)

        return TOKEN.sub(sub, text)

    return "".join(text if is_code else prose(text) for is_code, text in chunks(page.body))


# --- writing -------------------------------------------------------------------


def toml_value(v):
    if isinstance(v, bool):
        return "true" if v else "false"
    if isinstance(v, int):
        return str(v)
    return '"%s"' % str(v).replace("\\", "\\\\").replace('"', '\\"')


def raw_wrap(body: str) -> str:
    """Hide the body from Zola's shortcode pass.

    The documents are plain markdown, not templates, and some of them contain
    `{{` and `{%` that Tera would otherwise try to render.  `{% raw %}`
    suppresses only shortcodes; markdown still renders.
    """
    if not body.strip():
        return body
    return "{% raw %}\n" + body + "\n{% endraw %}\n"


def write_page(site: Site, page: Page) -> None:
    front = dict(page.front)
    front["title"] = page.title
    extra = dict(front.pop("extra", {}))
    extra["source"] = page.source
    lines = ["+++"]
    for key in ["title"] + [k for k in front if k != "title"]:
        lines.append("%s = %s" % (key, toml_value(front[key])))
    lines.append("[extra]")
    for k, v in extra.items():
        lines.append("%s = %s" % (k, toml_value(v)))
    lines.append("+++")
    lines.append("")
    dest = CONTENT / page.dest
    dest.parent.mkdir(parents=True, exist_ok=True)
    dest.write_text("\n".join(lines) + raw_wrap(rewrite(site, page)), encoding="utf-8")


# --- design system -------------------------------------------------------------


def css_value(value) -> str:
    if isinstance(value, str):
        m = re.fullmatch(r"\{([A-Za-z0-9_.-]+)\}", value)
        if m:
            return "var(--%s)" % m.group(1)
    return str(value)


def tokens_css(tokens: dict) -> str:
    themes = [t["id"] for t in tokens["color"]["themes"]]
    first, rest = themes[0], themes[1:]
    base, themed = [], {t: [] for t in rest}

    for tok in tokens["color"]["tokens"]:
        value = tok["value"]
        if isinstance(value, str):
            value = {first: value}
        base.append("  --%s: %s;" % (tok["name"], css_value(value[first])))
        for t in rest:
            v = value.get(t)
            # An alias resolves against the theme's own values, so it needs
            # no second declaration.
            if v is not None and v != value[first]:
                themed[t].append("  --%s: %s;" % (tok["name"], css_value(v)))

    for family, stack in tokens["type"]["families"].items():
        base.append("  --font-%s: %s;" % (family, stack))

    for family, group in tokens.items():
        if family in ("name", "version", "color", "type") or not isinstance(group, dict):
            continue
        for tok in group.get("tokens", []):
            value = tok["value"]
            if isinstance(value, dict):
                base.append("  --%s: %s;" % (tok["name"], value[first]))
                for t in rest:
                    if t in value:
                        themed[t].append("  --%s: %s;" % (tok["name"], value[t]))
            else:
                base.append("  --%s: %s;" % (tok["name"], css_value(value)))

    out = ["/* %s — generated from tokens.json by sync.py; do not edit. */" % tokens["name"], ""]
    for font in tokens["type"]["fonts"]:
        out += [
            "@font-face {",
            '  font-family: "%s";' % font["family"],
            '  src: url("%s") format("woff2");' % font["file"],
            "  font-weight: %s;" % font["weight"],
            "  font-style: %s;" % font.get("style", "normal"),
            "  font-display: swap;",
            "}",
        ]
    out += ["", ":root {"] + base + ["}"]
    for t in rest:
        # Without the theme script, follow the system; with it, follow
        # data-theme on <html>.
        out += ["", ":root[data-theme=\"%s\"] {" % t] + themed[t] + ["}"]
        out += [
            "",
            "@media (prefers-color-scheme: %s) {" % t,
            "  :root:not([data-theme=\"%s\"]) {" % first,
        ]
        out += ["  " + line for line in themed[t]]
        out += ["  }", "}"]
    return "\n".join(out) + "\n"


def sync_design_system() -> None:
    (STATIC / "fonts").mkdir(parents=True, exist_ok=True)
    for f in sorted((DESIGN_SYSTEM / "fonts").iterdir()):
        shutil.copy2(f, STATIC / "fonts" / f.name)
    shutil.copy2(DESIGN_SYSTEM / "lattice.css", STATIC / "lattice.css")
    shutil.copy2(DESIGN_SYSTEM / "lattice.js", STATIC / "lattice.js")
    tokens = json.loads((DESIGN_SYSTEM / "tokens.json").read_text(encoding="utf-8"))
    (STATIC / "tokens.css").write_text(tokens_css(tokens), encoding="utf-8")


# --- main ----------------------------------------------------------------------


def main() -> int:
    if not (ROOT / "DESIGN.md").is_file():
        print("no DESIGN.md next to www/ -- run this from a latti checkout", file=sys.stderr)
        return 1

    for name in GENERATED:
        if (CONTENT / name).exists():
            shutil.rmtree(CONTENT / name)

    design, sections = design_pages()
    pages = design + plan_pages() + package_pages()
    site = Site(pages, sections)
    for page in pages:
        write_page(site, page)

    sync_design_system()
    print("synced %d pages into content/ and the design system into static/" % len(pages))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
