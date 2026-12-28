"""Fills the offline guide from the manual, the setup files and JSY CSS. Without --write it only checks.

python3 -I -B tests/guide.py --write                    after a change in the manual
python3 -I -B tests/guide.py --write jsy-css-1.0.0.tgz  after a change in the look, or for another version of JSY CSS
"""
import hashlib
import json
import re
import sys
import tarfile
from html import escape
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
MANUAL = ROOT / "MANUAL.md"
PAGE = ROOT / "Guide.html"


def anchor(title):
    return re.sub(r"[^\w -]", "", title.lower()).replace(" ", "-")


def inline(text):
    """Only code, bold and links, within the manual or to an https address. Everything else is escaped."""
    def token(match):
        code, strong, label, target = match.groups()
        if code:
            return f"<code>{code}</code>"
        if strong:
            return f"<strong>{strong}</strong>"
        if target.startswith("#"):
            target = "MANUAL.md" + target
        return f'<a href="{target}" target="_blank" rel="noopener noreferrer">{label}</a>'

    return re.sub(r"`([^`]+)`|\*\*(.+?)\*\*|\[([^\]]+)\]\((#[\w-]+|https://[\w./-]+)\)", token, escape(text, quote=False))


def parts_of(body, path):
    parts = re.split(r"^##### (.+)\n", body.strip(), flags=re.M)
    if parts[0] or len(parts) < 3:
        raise SystemExit(f"{path}: the article needs parts that start with #####")
    # A reference to look something up. Numbers would say that every part has to be done, one after the other.
    yield '<div class="jsy-stack">'
    for title, text in zip(parts[1::2], parts[2::2]):
        yield f'<section class="jsy-stack"><h2 class="jsy-developer__subtitle">{inline(title)}</h2>'
        blocks = re.split(r"^```(bash|powershell|text)\n(.*?)\n```$", text, flags=re.M | re.S)
        for index in range(0, len(blocks), 3):
            if index:
                yield f'<pre data-lang="{blocks[index - 2]}">{escape(blocks[index - 1], quote=False)}</pre>'
            for part in filter(None, (p.strip() for p in blocks[index].split("\n\n"))):
                if "```" in part or part.startswith(("#", "|", ">")):
                    raise SystemExit(f"{path}: the guide cannot show this: {part[:50]}")
                if part.startswith("- "):
                    items = "".join(f"<li>{inline(line[2:])}</li>" for line in part.splitlines())
                    yield f"<ul>{items}</ul>"
                else:
                    yield f"<p>{inline(' '.join(part.splitlines()))}</p>"
        yield "</section>"
    yield "</div>"


def articles(source):
    """One article for every script a person runs. Its heading names the file."""
    section = source.split("\n## C. ", 1)[1].split("\n## D. ", 1)[0]
    listed = (ROOT / "workspace-assets.manifest").read_text(encoding="utf-8").splitlines()
    for entry in re.split(r"^### ", section, flags=re.M)[1:]:
        heading, body = entry.split("\n", 1)
        path = heading.strip("`")
        if path.replace("<system>", "centos") not in listed:
            raise SystemExit(f"The manual describes a script that is not in the release: {path}")
        intro = re.match(r"\s*\*\*([^*\n]+)\*\*\. ([^\n]+)\n\n", body)
        if not intro:
            raise SystemExit(f"{path}: start the article with **Title**. and one line of text")
        title, summary = intro.groups()
        yield f'<article data-path="{escape(path)}" data-title="{escape(title)}" data-summary="{escape(summary)}">'
        yield from parts_of(body[intro.end():], path)
        yield "</article>"


def facts():
    systems = {}
    for name in ("centos", "ubuntu", "debian"):
        text = (ROOT / f"scripts/linux/{name}/system.psd1").read_text(encoding="utf-8")
        systems[name] = {key.lower(): re.search(rf"^\s*{key}\s*=\s*'([^']+)'", text, re.M)[1]
                         for key in ("Name", "Distribution")}
    return f"const systems={json.dumps(systems, ensure_ascii=False)}\n"


def swap(page, pattern, text):
    page, count = re.subn(pattern, lambda _: text, page, flags=re.M | re.S)
    if count != 1:
        raise SystemExit(f"The guide needs exactly one place for {pattern}")
    return page


# The look comes from JSY CSS alone. The guide holds the parts it uses, so that it stays one file that works offline.
CLASS = r"(?<![\w-])jsy-[a-z0-9]+(?:-[a-z0-9]+)*(?:(?:__|--)[a-z0-9]+(?:-[a-z0-9]+)*)*"
STYLE = re.compile(r"<style>\n/\* JSY CSS (\S+), package SHA-256 ([0-9a-f]{64}), these parts SHA-256 ([0-9a-f]{64}) \*/\n(.*?)\n</style>", re.S)
SHAPES = re.compile(r"^const shapes=(\{.*\})$", re.M)


def dressed(page, package):
    """The guide with the stylesheets and icons that it uses, taken from the package."""
    with tarfile.open(package) as archive:
        def read(name):
            return archive.extractfile("package/" + name).read().decode("utf-8")
        known, version = json.loads(read("parts.json")), json.loads(read("package.json"))["version"]
        icons = {name: icon["d"] for group in ("desktop", "core") for name, icon in json.loads(read(f"icons/{group}.json")).items()}
        plain = re.sub(r"<style>.*?</style>", "", page, flags=re.S)
        blocks = {known["blocks"].get(re.split("__|--", name)[0]) for name in re.findall(CLASS, plain)}
        css = "\n".join(read(name).strip() for name in ("foundation.css", *known["order"]) if name == "foundation.css" or name in blocks)
    if "</" in css or "*/\n" in css or re.search(r"url\((?!\"?data:)|@import", css):
        raise SystemExit("A stylesheet of JSY CSS does not fit into the guide")
    shapes = json.dumps({name: icons[name] for name in json.loads(SHAPES.search(page)[1])}, separators=(",", ":"))
    page = SHAPES.sub(lambda _: f"const shapes={shapes}", page)
    digests = [hashlib.sha256(data).hexdigest() for data in (Path(package).read_bytes(), (css + shapes).encode())]
    return swap(page, r"<style>.*?</style>", f"<style>\n/* JSY CSS {version}, package SHA-256 {digests[0]}, these parts SHA-256 {digests[1]} */\n{css}\n</style>")


def check_look(page):
    style, shapes = STYLE.search(page), SHAPES.search(page)
    if not style or not shapes or page.count("<style") != 1:
        raise SystemExit("The guide needs exactly one style element, written by tests/guide.py from JSY CSS")
    if hashlib.sha256((style[4] + shapes[1]).encode()).hexdigest() != style[3]:
        raise SystemExit("The styles or icons of the guide were changed by hand. Change JSY CSS instead")
    rest = page.replace(style[0], "")
    if re.search(r"\bstyle=|\.style\b|cssText|<link", rest):
        raise SystemExit("The guide sets a style of its own")
    other = {name for text in re.findall(r"""class="([^"'+]*)""", rest) for name in text.split() if not name.startswith("jsy-")} - {"jsy"}
    unknown = {name for name in re.findall(CLASS, rest) if not re.search(rf"\.{name}(?![\w-])", style[4])}
    if other or unknown:
        raise SystemExit(f"JSY CSS has no style in the guide for: {', '.join(sorted(other | unknown))}")


def main():
    source = MANUAL.read_text(encoding="utf-8")
    page = PAGE.read_text(encoding="utf-8")
    version, = re.findall(r"^\*\*Manual version\*\* `(v\d+\.\d+\.\d+(?:-[a-z0-9.-]+)?)`$", source, re.M)
    for name in ("MANUAL.md", "README.md"):
        if ("**This is a preview.**" in (ROOT / name).read_text(encoding="utf-8")) != ("preview" in version):
            raise SystemExit(f"{name} has to say that this is a preview exactly when the version {version} says so")
    package = next((name for name in sys.argv[1:] if name != "--write"), None)
    expected = swap(page, r'(?<=id="wVersion">)[^<]*', version)
    expected = swap(expected, r"^const guideVersion='[^']*'$", f"const guideVersion='{version}'")
    expected = swap(expected, r"^const systems=.*?(?=// End of written facts$)", facts())
    expected = swap(expected, r'<template id="wArticles">.*?</template>',
                    "\n".join(['<template id="wArticles">', *articles(source), "</template>"]))
    if package:
        expected = dressed(expected, package)
    check_look(expected)
    known = {anchor(title) for title in re.findall(r"^#{1,6} (.+)$", source, re.M)}
    for name, text in (("manual", source), ("guide", expected)):
        unknown = set(re.findall(r"(?:\]\(|MANUAL\.md)#([\w-]+)", text)) - known
        if unknown:
            raise SystemExit(f"The {name} links to headings that do not exist: {', '.join(sorted(unknown))}")
    if page != expected:
        if "--write" not in sys.argv[1:]:
            raise SystemExit("The guide is older than the manual. Run: python3 -I -B tests/guide.py --write")
        PAGE.write_text(expected, encoding="utf-8")


if __name__ == "__main__":
    main()
