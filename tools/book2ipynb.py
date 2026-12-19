#!/usr/bin/env python3
"""把 geometry 電子書 index.html 轉成 leanbook ipynb。

- 章節文字 -> Markdown cell（標題/段落/列表/表格/callout/練習）
- figure.lean-block -> code cell，data-tip 解說轉 --@ 標註（上一行）
- .math-block -> Markdown（保留 $...$ TeX）
- .mermaid -> ```mermaid fence；pre.shell -> ```bash fence
用法: book2ipynb.py index.html out.ipynb
"""
import html, json, re, sys
from html.parser import HTMLParser

VOID = {"br", "hr", "img", "meta", "link", "input"}

class Node:
    def __init__(self, tag, attrs):
        self.tag = tag; self.attrs = dict(attrs); self.children = []
    def cls(self): return self.attrs.get("class", "")
    def text(self):
        out = []
        for c in self.children:
            out.append(c if isinstance(c, str) else c.text())
        return "".join(out)

class Parser(HTMLParser):
    def __init__(self):
        super().__init__(convert_charrefs=True)
        self.root = Node("root", []); self.stack = [self.root]
    def handle_starttag(self, tag, attrs):
        n = Node(tag, attrs); self.stack[-1].children.append(n)
        if tag not in VOID: self.stack.append(n)
    def handle_startendtag(self, tag, attrs):
        self.stack[-1].children.append(Node(tag, attrs))
    def handle_endtag(self, tag):
        for i in range(len(self.stack) - 1, 0, -1):
            if self.stack[i].tag == tag:
                del self.stack[i:]; return
    def handle_data(self, data):
        self.stack[-1].children.append(data)

def inline(node):
    """HTML inline -> markdown。"""
    if isinstance(node, str):
        return re.sub(r"\s+", " ", node)
    inner = "".join(inline(c) for c in node.children)
    t = node.tag
    if t == "strong" or t == "b": return f"**{inner.strip()}**"
    if t == "em" or t == "i": return f"*{inner.strip()}*"
    if t == "code": return f"`{inner.strip()}`"
    if t == "a":
        href = node.attrs.get("href", "")
        if href.startswith("#") or not href: return inner
        return f"[{inner.strip()}]({href})"
    if t == "br": return "\n"
    if t == "sup": return f"^{inner.strip()}^"
    if t == "sub": return f"~{inner.strip()}~"
    return inner

cells = []
md_buf = []

def flush_md():
    text = "\n\n".join(x.strip() for x in md_buf if x.strip())
    md_buf.clear()
    if text:
        cells.append({"cell_type": "markdown", "metadata": {},
                      "source": [l + "\n" for l in text.split("\n")]})

def add_md(text):
    if text.strip(): md_buf.append(text.strip())

def lean_cell(figure):
    flush_md()
    lines = []
    def walk(n):
        if isinstance(n, Node):
            if "code-line" in n.cls():
                code = n.text()
                tip = n.attrs.get("data-tip", "").strip()
                if tip:
                    lines.append(f"--@ {tip}")
                lines.append(code)
                return
            for c in n.children: walk(c)
    walk(figure)
    caption = ""
    for c in figure.children:
        if isinstance(c, Node) and c.tag == "figcaption":
            caption = inline(c).strip()
    src = "\n".join(lines) + "\n"
    cells.append({"cell_type": "code", "metadata": {}, "execution_count": None,
                  "outputs": [], "source": [l + "\n" for l in src.split("\n")[:-1]]})
    if caption:
        add_md(f"*{caption}*")

def table_md(table):
    rows = []
    def walk(n):
        if isinstance(n, Node):
            if n.tag == "tr":
                cells_ = [inline(c).strip().replace("|", "\\|")
                          for c in n.children if isinstance(c, Node) and c.tag in ("th", "td")]
                if cells_: rows.append(cells_)
                return
            for c in n.children: walk(c)
    walk(table)
    if not rows: return ""
    width = max(len(r) for r in rows)
    rows = [r + [""] * (width - len(r)) for r in rows]
    out = ["| " + " | ".join(rows[0]) + " |",
           "|" + "---|" * width]
    out += ["| " + " | ".join(r) + " |" for r in rows[1:]]
    return "\n".join(out)

def block(node):
    if isinstance(node, str):
        if node.strip(): add_md(node.strip())
        return
    t, cls = node.tag, node.cls()
    if t in ("script", "style", "nav", "header", "footer"):
        return
    if t == "figure" and "lean-block" in cls:
        lean_cell(node); return
    if "math-block" in cls:
        add_md(node.text().strip()); return
    if "mermaid" in cls:
        add_md("```mermaid\n" + node.text().strip() + "\n```"); return
    if t == "pre":
        lang = "bash" if "shell" in cls else ""
        add_md(f"```{lang}\n" + node.text().strip("\n") + "\n```"); return
    if t in ("h1", "h2", "h3", "h4"):
        if t in ("h2", "h3"): flush_md()
        add_md("#" * int(t[1]) + " " + inline(node).strip()); return
    if t == "p":
        add_md(inline(node).strip()); return
    if t in ("ul", "ol"):
        items = []
        for i, c in enumerate([c for c in node.children if isinstance(c, Node) and c.tag == "li"]):
            mark = f"{i+1}." if t == "ol" else "-"
            items.append(f"{mark} " + inline(c).strip())
        add_md("\n".join(items)); return
    if t == "table":
        add_md(table_md(node)); return
    if t == "dl":
        items = []
        dt = None
        for c in node.children:
            if isinstance(c, Node) and c.tag == "dt": dt = inline(c).strip()
            elif isinstance(c, Node) and c.tag == "dd":
                items.append(f"- **{dt}**：{inline(c).strip()}")
        add_md("\n".join(items)); return
    if t == "details":
        for c in node.children:
            if isinstance(c, Node) and c.tag == "summary":
                add_md(f"**{inline(c).strip()}**")
            else:
                block(c)
        return
    if "callout" in cls or "exercise" in cls or "answer" in cls or "footnote" in cls:
        inner = []
        saved = md_buf[:]; md_buf.clear()
        for c in node.children: block(c)
        inner = md_buf[:]; md_buf.clear(); md_buf.extend(saved)
        text = "\n\n".join(inner)
        text = "\n".join(
            ("**" + l.lstrip("# ").strip() + "**") if l.startswith("#") else l
            for l in text.split("\n"))
        if text:
            add_md("\n".join("> " + l if l else ">" for l in text.split("\n")))
        return
    if t == "hr":
        add_md("---"); return
    for c in node.children:
        block(c)

def main():
    src, dst = sys.argv[1], sys.argv[2]
    parser = Parser()
    parser.feed(open(src, encoding="utf-8").read())
    # 找 main 或 body
    def find(n, tag):
        if isinstance(n, Node):
            if n.tag == tag: return n
            for c in n.children:
                r = find(c, tag)
                if r: return r
    body = find(parser.root, "main") or find(parser.root, "body") or parser.root
    block(body)
    flush_md()
    nb = {"cells": cells,
          "metadata": {"kernelspec": {"display_name": "Lean 4", "language": "lean4", "name": "lean4"},
                       "language_info": {"name": "lean4"}},
          "nbformat": 4, "nbformat_minor": 5}
    with open(dst, "w", encoding="utf-8") as f:
        json.dump(nb, f, ensure_ascii=False, indent=1)
    md = sum(1 for c in cells if c["cell_type"] == "markdown")
    code = sum(1 for c in cells if c["cell_type"] == "code")
    print(f"{dst}: {len(cells)} cells (markdown {md}, code {code})")

if __name__ == "__main__":
    main()
