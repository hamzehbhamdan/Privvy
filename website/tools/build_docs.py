#!/usr/bin/env python3
"""Builds website/docs.html from website/docs.md.

docs.md is the source: edit it, then run `python3 website/tools/build_docs.py`. The Markdown stays published beside
the page (and listed in llms.txt) for AI tools, so the two always say the same thing. No third-party packages: this
reads only the Markdown that docs.md uses (headings, paragraphs, lists, tables, fenced code, a blockquote, and inline
code, bold, italics and links).
"""
import html
import re
from pathlib import Path

SITE = Path(__file__).resolve().parent.parent
LIST_ITEM = re.compile(r"^(\d+\.|-) ")


def slug(text):
    text = re.sub(r"<[^>]+>", "", text).lower()
    text = re.sub(r"[^a-z0-9 -]", "", text)
    return re.sub(r"\s+", "-", text.strip())


def inline(text):
    out = []
    for part in re.split(r"(`[^`]+`)", text):
        if part.startswith("`") and part.endswith("`") and len(part) > 1:
            out.append("<code>" + html.escape(part[1:-1], quote=False) + "</code>")
            continue
        part = html.escape(part, quote=False)
        part = re.sub(r"\*\*(.+?)\*\*", r"<strong>\1</strong>", part)
        part = re.sub(r"(?<![\w*])\*(?!\s)(.+?)(?<!\s)\*(?![\w*])", r"<em>\1</em>", part)
        part = re.sub(r"\[([^\]]+)\]\(([^)\s]+)\)", r'<a href="\2">\1</a>', part)
        out.append(part)
    # Links whose text is code: [`x`](y) arrives split, so join the pieces back up.
    joined = "".join(out)
    return re.sub(r"\[(<code>[^<]*</code>)\]\(([^)\s]+)\)", r'<a href="\2">\1</a>', joined)


def indent_of(line):
    return len(line) - len(line.lstrip(" "))


def is_block_start(lines, i):
    line = lines[i]
    return (line.startswith("```") or re.match(r"^#{1,4} ", line) or line.startswith(">")
            or LIST_ITEM.match(line) or (line.startswith("|") and i + 1 < len(lines)
                                         and re.match(r"^\|[\s:|-]+\|$", lines[i + 1])))


def table(rows):
    def cells(row):
        return [c.strip() for c in row.strip().strip("|").split("|")]
    head, body = cells(rows[0]), [cells(r) for r in rows[2:]]
    out = ['<div class="tblwrap"><table>', "<thead><tr>"]
    out += ["<th>" + inline(c) + "</th>" for c in head]
    out.append("</tr></thead><tbody>")
    for r in body:
        out.append("<tr>" + "".join("<td>" + inline(c) + "</td>" for c in r) + "</tr>")
    out.append("</tbody></table></div>")
    return "".join(out)


def blocks(lines, toc=None):
    out, i = [], 0
    while i < len(lines):
        line = lines[i]
        if not line.strip():
            i += 1
            continue
        if line.startswith("```"):
            lang = line[3:].strip()
            j = i + 1
            while j < len(lines) and not lines[j].startswith("```"):
                j += 1
            code = html.escape("\n".join(lines[i + 1:j]), quote=False)
            cls = f' class="language-{lang}"' if lang else ""
            out.append(f"<pre><code{cls}>{code}</code></pre>")
            i = j + 1
            continue
        m = re.match(r"^(#{1,4}) (.*)$", line)
        if m:
            level, text = len(m.group(1)), m.group(2)
            body = inline(text)
            if level == 1:
                out.append(f'<h1 class="serif">{body}</h1>')
            else:
                hid = slug(body)
                if toc is not None and level == 2:
                    toc.append((hid, body))
                out.append(f'<h{level} id="{hid}">{body}<a class="anchor" href="#{hid}" aria-label="Link to this section">#</a></h{level}>')
            i += 1
            continue
        if line.startswith(">"):
            j = i
            while j < len(lines) and lines[j].startswith(">"):
                j += 1
            text = " ".join(l.lstrip(">").strip() for l in lines[i:j])
            out.append(f'<p class="lead">{inline(text)}</p>')
            i = j
            continue
        if line.startswith("|") and i + 1 < len(lines) and re.match(r"^\|[\s:|-]+\|$", lines[i + 1]):
            j = i
            while j < len(lines) and lines[j].startswith("|"):
                j += 1
            out.append(table(lines[i:j]))
            i = j
            continue
        m = LIST_ITEM.match(line)
        if m:
            ordered = m.group(1) != "-"
            items, j = [], i
            while j < len(lines):
                m2 = LIST_ITEM.match(lines[j])
                if not m2 or (m2.group(1) != "-") != ordered:
                    break
                width = len(m2.group(0))
                item = [lines[j][width:]]
                j += 1
                while j < len(lines) and (not lines[j].strip() or indent_of(lines[j]) >= width):
                    if not lines[j].strip() and (j + 1 >= len(lines) or (indent_of(lines[j + 1]) < width
                                                                         and not LIST_ITEM.match(lines[j + 1]))):
                        break
                    item.append(lines[j][width:] if lines[j].strip() else "")
                    j += 1
                while j < len(lines) and not lines[j].strip() and j + 1 < len(lines) and LIST_ITEM.match(lines[j + 1]):
                    j += 1
                items.append(item)
            tag = "ol" if ordered else "ul"
            out.append(f"<{tag}>")
            for item in items:
                inner = blocks(item)
                if inner.count("<p>") == 1 and inner.startswith("<p>"):
                    inner = inner[3:].replace("</p>", "", 1)
                out.append(f"<li>{inner}</li>")
            out.append(f"</{tag}>")
            i = j
            continue
        j = i
        para = []
        while j < len(lines) and lines[j].strip() and (j == i or not is_block_start(lines, j)):
            para.append(lines[j].strip())
            j += 1
        out.append(f"<p>{inline(' '.join(para))}</p>")
        i = j
    return "\n".join(out)


PAGE = """<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>finances command-line reference: Finances docs</title>
<meta name="description" content="The full reference for finances, the read-only command-line tool inside Finances for Mac: every command and option, the JSON fields, exit codes, locking and privacy.">
<link rel="icon" href="images/icon.png">
<link rel="alternate" type="text/markdown" href="docs.md" title="This page as Markdown">
<link rel="preconnect" href="https://fonts.googleapis.com">
<link rel="preconnect" href="https://fonts.gstatic.com" crossorigin>
<link href="https://fonts.googleapis.com/css2?family=Newsreader:opsz,wght@6..72,400;6..72,500&amp;display=swap" rel="stylesheet">
<link rel="stylesheet" href="styles.css">
<link rel="stylesheet" href="docs.css">
</head>
<body>
<div id="top" class="page lt">
<!-- Built from docs.md by tools/build_docs.py. Edit docs.md, not this file. -->
<header class="wrap nav">
<a href="index.html" aria-label="Finances home" style="display:flex;align-items:center;gap:10px;color:#ECEFEA;text-decoration:none;margin-right:auto;min-height:44px">
<img src="images/icon.png" alt="" style="width:34px;height:34px;border-radius:8px;display:block">
<span class="serif" style="font-size:25px;letter-spacing:-.01em">Finances</span>
</a>
<nav class="links" aria-label="Pages">
<a href="index.html">Overview</a>
<a href="developers.html" aria-current="true">Developer Tools</a>
<a href="encryption.html">Security</a>
</nav>
</header>
<div class="wrap refdoc">
<aside class="refdoc-side">
<details class="refdoc-toc" open>
<summary>On this page</summary>
<nav aria-label="On this page"><ol>
{toc}
</ol></nav>
</details>
<div class="refdoc-md">
<span class="lbl">For AI tools</span>
<a href="docs.md">This page as Markdown</a>
<a href="llms.txt">llms.txt</a>
<button type="button" id="copymd">Copy as Markdown</button>
</div>
</aside>
<main class="refdoc-main">
<article class="prose">
{body}
</article>
</main>
</div>
<footer class="wrap" style="display:flex;flex-wrap:wrap;gap:12px 32px;justify-content:space-between;align-items:center;padding-block:28px 40px;border-top:1px solid rgba(236,239,234,.08);font-size:14px;color:#8D9893">
<span style="display:flex;align-items:center;gap:10px"><img src="images/icon.png" alt="" style="width:22px;height:22px;border-radius:5px"><span class="serif" style="font-size:18px;color:#ECEFEA">Finances</span><span>for iPhone and Mac</span></span>
<span style="display:flex;flex-wrap:wrap;gap:6px 20px"><a href="index.html">Overview</a><a href="developers.html">Developer Tools</a><a href="encryption.html">Security</a><a href="ask.html">How Ask works</a></span>
<span>Examples on this page come from the app's demo mode: made-up banks, made-up money.</span>
</footer>
</div>
<script>
(() => {
  // On a narrow screen the contents start folded, so the reference comes first.
  if (matchMedia('(max-width: 900px)').matches) document.querySelector('.refdoc-toc').removeAttribute('open');
  // Mark the section being read in the contents.
  const links = new Map([...document.querySelectorAll('.refdoc-toc a')].map((a) => [a.getAttribute('href').slice(1), a]));
  const spy = new IntersectionObserver((es) => {
    es.forEach((e) => {
      if (!e.isIntersecting) return;
      links.forEach((a) => a.removeAttribute('aria-current'));
      links.get(e.target.id)?.setAttribute('aria-current', 'true');
    });
  }, { rootMargin: '0px 0px -70% 0px' });
  document.querySelectorAll('.prose h2[id]').forEach((h) => spy.observe(h));
  const btn = document.getElementById('copymd');
  btn.addEventListener('click', async () => {
    const say = (t) => { btn.textContent = t; setTimeout(() => { btn.textContent = 'Copy as Markdown'; }, 1600); };
    try {
      const md = await (await fetch('docs.md')).text();
      await navigator.clipboard.writeText(md);
      say('Copied');
    } catch (e) {
      say('Open the Markdown instead');
    }
  });
})();
</script>
</body>
</html>
"""


def main():
    source = (SITE / "docs.md").read_text()
    toc = []
    body = blocks(source.splitlines(), toc)
    toc_html = "\n".join(f'<li><a href="#{hid}">{re.sub(r"<[^>]+>", "", text)}</a></li>' for hid, text in toc)
    (SITE / "docs.html").write_text(PAGE.replace("{toc}", toc_html).replace("{body}", body))
    print(f"docs.html: {len(toc)} sections")


if __name__ == "__main__":
    main()
