# The Lattice website

A [Zola](https://www.getzola.org/) site. The home page lives here; everything
else is the repository's own markdown, which `sync.py` mirrors into
`content/` before each build. Zola comes from mise (`mise.toml` here).

```sh
mise run serve     # sync, then http://127.0.0.1:1111
mise run build     # sync, then build into public/
mise run sync      # only regenerate content/ and static/
```

`zola serve` does not notice a change made outside `www/`. Run `mise run
sync` again after editing `DESIGN.md`, `PLAN.md` or a README.

## What sync.py does

- splits `DESIGN.md` at its `##` headings into one page per section under
  `content/design/`, with the preamble as the section's index, and raises
  every heading inside a section by one level;
- copies `PLAN.md` to `content/plan/_index.md`, and the package READMEs
  listed in `PACKAGE_PAGES` (plus `EXACT.md`, `GRAMMAR.md`,
  `latti/test/projects/README.md` and `harness/README.md`) to
  `content/packages/`;
- takes each page's title from its first `#` heading;
- rewrites relative markdown links into Zola's `@/...` form, translating
  GitHub's heading anchors into Zola's. Zola resolves those at build time,
  so `zola build` fails on a link that has gone stale. A link to a file the
  site does not carry goes to GitHub;
- turns every `§N` outside code into a link. A file name right before it
  (`` `PLAN.md` §3 ``) says which document it numbers; otherwise it is
  `DESIGN.md`, except in `EXACT.md` and the `latti-parsing` README, where it
  is `EXACT.md`. `SECTION_OVERRIDES` lists the few bare references that mean
  something else. Writing the file name in the source is better than adding
  to that list;
- turns a bold `**Implemented.**`, `**Partial.**`, `**Planned.**` or
  `**Open.**` into the design system's status label: implemented is
  filled with a solid border, partial half-filled and solid, planned hollow
  and dashed, open hollow and dotted;
- copies `design-system/` into `static/` and generates `static/tokens.css`
  from `design-system/tokens.json`.

What it writes is listed in `.gitignore` and not checked in.

## The design system

`design-system/` is a copy of the files of the Lattice design system
(<https://claude.ai/artifact/7ccf8TNgjG2JzM4JhHhHXJ>): `tokens.json`, the
component stylesheet and script (`lattice.css`, `lattice.js`), and the Atkinson Hyperlegible fonts under the SIL
Open Font License. Replace them from the design system rather than editing
them here. `static/site.css` holds what the website adds: the home page
layout, the mapping of Zola's markdown output onto the design system's
components, and the syntax-highlighting roles. `static/site.js` turns code
blocks into the design system's code block with a copy button. Every page
works without script.

`static/favicon.svg` is the design system's 16px favicon drawing with its
light and dark inks; `favicon-32.png` is its PNG fallback.

## Publishing

`base_url` in `config.toml` is `https://latti-build.github.io/latti`, the
GitHub Pages URL for `latti-build/latti`. Every URL on the site is built from
it. CI's `pages` job already publishes the Haddock documentation of each
release at that URL (`.github/workflows/ci.yml`), so the site needs a URL of
its own, and `base_url` set to it, before it is deployed. There is no deploy
workflow for the site.
