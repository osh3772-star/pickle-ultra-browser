#!/usr/bin/env python3
"""page-outline.py — a compact list of what a planner may select on a page.

The judgement gate (bin/nl-run.mjs) gives a model the page *text* so it can
answer, but text has no structure: every link became a word, so a plan that
says "extract the download link" has no selector to put in the step. This
script turns the raw HTML the L0 lane already downloaded into the smallest
thing that is enough to choose one:

    title<TAB>Page title
    count<TAB>h2=7 a=191 tr=12
    h2<TAB>sel=h2<TAB>"Key words for use in RFCs ..."
    a<TAB>sel=a[href="/about/"]<TAB>href="/about/"<TAB>"About"

Two facts per line, never a guess:
  * ``sel=`` is the most specific selector the element's own attributes
    support (`a[href=...]`, `input[name=...]`), otherwise the tag name. It is
    a hint for the planner, not a promise that it matches one element; the
    page is the authority and the runner re-counts what a selector matched.
  * ``count`` is the number of elements of that tag the outline saw, so a
    planner knows that `h2` is a list and `tr` is not one row.

Site chrome is not content: elements inside nav/header/footer/aside are left
out (a 191-link menu would spend the whole budget before the article), as are
anchors with no text and `javascript:`/`#` hrefs. Per-tag caps keep one long
table from crowding out the headings.

Usage: page-outline.py [--max-lines N] [--max-text N] [--tags h2,a] [--text] < page.html
       page-outline.py --text ... prints the content-area TEXT instead of the outline.
       The gate uses both on the same document: the planner then never sees a menu
       in the text that is missing from the element list, which is the mismatch it
       otherwise stops to reason about.
Output goes to stdout; an unreadable document still prints the header lines.
No I/O beyond stdin/stdout, no dependencies.
"""
import argparse
import sys
from html.parser import HTMLParser

DEFAULT_TAGS = ("title", "h1", "h2", "h3", "h4", "h5", "h6", "a", "button",
                "input", "select", "textarea", "img", "table", "tr", "th")
VOID = {"input", "img", "br", "hr", "meta", "link", "source", "area", "base", "col", "embed"}
SKIP_TEXT = {"script", "style", "noscript", "template"}
CHROME = {"nav", "header", "footer", "aside"}
TAG_CAP = {"a": 80, "tr": 25, "img": 10, "input": 15, "button": 15, "th": 15}
DEFAULT_CAP = 40
BLOCK = {"p", "div", "section", "article", "li", "ul", "ol", "tr", "td", "th", "table",
         "h1", "h2", "h3", "h4", "h5", "h6", "br", "blockquote", "pre", "dd", "dt"}


def clip(text, n):
    text = " ".join((text or "").split())
    if len(text) > n:
        return text[: n - 1] + "…"
    return text


def attrval(attrs, name):
    for k, v in attrs:
        if k == name and v is not None:
            return v
    return None


def css_string(value):
    # A selector is one quoted string; a backslash or quote in the attribute
    # would end it early, so escape exactly what CSS escapes.
    return value.replace("\\", "\\\\").replace('"', '\\"')


def selector_for(tag, attrs):
    if tag == "a":
        href = attrval(attrs, "href")
        if href:
            return 'a[href="%s"]' % css_string(href)
    if tag in ("input", "select", "textarea", "button"):
        name = attrval(attrs, "name")
        if name:
            return '%s[name="%s"]' % (tag, css_string(name))
        itype = attrval(attrs, "type")
        if itype and tag == "input":
            return 'input[type="%s"]' % css_string(itype)
    if tag == "img":
        alt = attrval(attrs, "alt")
        if alt:
            return 'img[alt="%s"]' % css_string(alt)
    return tag


class Outline(HTMLParser):
    def __init__(self, tags, max_text, keep_chrome=False):
        super().__init__(convert_charrefs=True)
        self.tags = tags
        self.max_text = max_text
        self.rows = []          # (tag, sel, extra, text) in closing order
        self.counts = {}
        self.title = ""
        self._stack = []
        self._skip = 0
        self._chrome = 0
        self._in_title = False
        self._text = []
        self.keep_chrome = keep_chrome

    def handle_starttag(self, tag, attrs):
        tag = tag.lower()
        if tag in SKIP_TEXT:
            self._skip += 1
            return
        if self._skip:
            return
        if tag in CHROME:
            if not self.keep_chrome:
                self._chrome += 1
                return
        if self._chrome:
            return
        if tag == "title":
            self._in_title = True
            return
        if tag in BLOCK:
            self._text.append("\n")
        if tag not in self.tags:
            return
        self.counts[tag] = self.counts.get(tag, 0) + 1
        if tag in VOID:
            extra = ""
            if tag == "input":
                extra = "type=%s" % (attrval(attrs, "type") or "text")
            elif tag == "img":
                extra = 'alt="%s"' % clip(attrval(attrs, "alt") or "", 60)
            self.rows.append((tag, selector_for(tag, attrs), extra, ""))
            return
        self._stack.append({"tag": tag, "attrs": attrs, "text": []})

    def handle_startendtag(self, tag, attrs):
        self.handle_starttag(tag, attrs)
        if tag.lower() not in VOID:
            self.handle_endtag(tag)

    def handle_endtag(self, tag):
        tag = tag.lower()
        if tag in SKIP_TEXT:
            self._skip = max(0, self._skip - 1)
            return
        if self._skip:
            return
        if tag in CHROME:
            if not self.keep_chrome:
                self._chrome = max(0, self._chrome - 1)
                return
        if self._chrome:
            return
        if tag == "title":
            self._in_title = False
            return
        for i in range(len(self._stack) - 1, -1, -1):
            if self._stack[i]["tag"] == tag:
                node = self._stack.pop(i)
                self.rows.append((node["tag"], selector_for(node["tag"], node["attrs"]),
                                  "", "".join(node["text"])))
                break

    def handle_data(self, data):
        if self._in_title:
            self.title += data
        if self._skip or self._chrome:
            return
        self._text.append(data)
        for node in self._stack:
            node["text"].append(data)

    def _keep(self, tag, sel, text):
        # An anchor that goes nowhere is not a choice a plan can make. One with
        # no text (a logo) still is, and its absence from the list used to make
        # the count line disagree with the rows — a planner then counted links
        # instead of planning.
        if tag == "a":
            href = sel[len('a[href="'):-2] if sel.startswith('a[href="') else ""
            if not href or href.startswith("#") or href.lower().startswith("javascript:"):
                return False
        return True

    def text(self):
        raw = "".join(self._text)
        lines = [" ".join(ln.split()) for ln in raw.split("\n")]
        return "\n".join(ln for ln in lines if ln)

    def render(self, max_lines):
        out = ["title\t%s" % clip(self.title, 120)]
        # The count line counts the rows this list actually carries, so a reader
        # never has to reconcile "a=31" with 30 lines: what is counted is what
        # is listed, and "more" below says when the list itself was cut.
        listed = {}
        for tag, sel, _extra, text in self.rows:
            if self._keep(tag, sel, text):
                listed[tag] = listed.get(tag, 0) + 1
        keys = [t for t in DEFAULT_TAGS if t in listed]
        out.append("count\t" + " ".join("%s=%d" % (t, listed[t]) for t in keys))
        # Said once, in the data: a planner that compares this list with the
        # page text (which still contains the menu) otherwise reads the
        # difference as a broken extractor and deliberates instead of planning.
        out.append("note\t" + ("selectable elements in document order (menu and footer included); count = rows listed" if self.keep_chrome
                               else "content area only, menu/footer not listed; count = rows listed"))
        # Rows were appended at their end tag, which for nested markup is not
        # document order; the tag counts are still exact, and the order reads
        # the way a page is written (inner text before its container).
        emitted = 0
        per_tag = {}
        skipped = 0
        for tag, sel, extra, text in self.rows:
            if not self._keep(tag, sel, text):
                skipped += 1
                continue
            cap = TAG_CAP.get(tag, DEFAULT_CAP)
            n = per_tag.get(tag, 0)
            if n >= cap:
                skipped += 1
                continue
            if emitted >= max_lines:
                skipped += 1
                continue
            per_tag[tag] = n + 1
            line = [tag, "sel=%s" % sel]
            if extra:
                line.append(extra)
            t = clip(text, self.max_text)
            if t:
                line.append('"%s"' % t)
            out.append("\t".join(line))
            emitted += 1
        if skipped:
            out.append("more\t%d element(s) not shown" % skipped)
        return out


def main(argv):
    ap = argparse.ArgumentParser(add_help=True)
    ap.add_argument("--max-lines", type=int, default=200)
    ap.add_argument("--max-text", type=int, default=90)
    ap.add_argument("--tags", default=",".join(DEFAULT_TAGS))
    ap.add_argument("--text", action="store_true")
    ap.add_argument("--keep-chrome", action="store_true",
                    help="list nav/header/footer/aside elements too (the text side may still omit them)")
    args = ap.parse_args(argv)
    tags = {t.strip().lower() for t in args.tags.split(",") if t.strip()}
    parser = Outline(tags, max(8, args.max_text), keep_chrome=args.keep_chrome)
    try:
        parser.feed(sys.stdin.read())
        parser.close()
    except Exception:
        # A malformed document still yields whatever was parsed: the planner
        # gets less, and the step it writes is checked against the real page.
        pass
    if args.text:
        sys.stdout.write(parser.text() + "\n")
        return 0
    for line in parser.render(max(1, args.max_lines)):
        print(line)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
