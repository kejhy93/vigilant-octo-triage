#!/usr/bin/env python3
"""Helpers for review.sh. Run with `python3 -I review_tools.py <command> ...`.

render <template> <vars.json>
    Print the template with {{KEY}} replaced by vars[KEY]. Values are inserted
    literally (no shell involved), so untrusted PR text is safe here.

build-review <structured.json> <diff-file> <meta.json>
    Turn the model's findings into a GitHub "create review" payload. Inline
    comments are kept only when path:line lies inside a hunk of the PR diff;
    everything else goes into the review body. Prints the payload JSON.

build-replies <structured.json> <state.json>
    Map follow-up replies onto GitHub endpoints. Only comment ids that are in
    state.toAnswer are accepted. Prints [{endpoint, body}].
"""
import json
import re
import sys

MARK = "<!-- vot -->"
SEVERITY_ORDER = {"blocking": 0, "major": 1, "minor": 2, "nit": 3}
MAX_BODY = 4000
MAX_FINDINGS = {"quick": 5, "standard": 10, "thorough": 25}


def load(path):
    with open(path, encoding="utf-8") as f:
        return json.load(f)


def clip(text, n=MAX_BODY):
    text = str(text or "").replace("<!--", "&lt;!--")  # never let model text forge our markers
    return text if len(text) <= n else text[: n - 1] + "…"


def render(template_path, vars_path):
    text = open(template_path, encoding="utf-8").read()
    values = load(vars_path)
    out = re.sub(r"\{\{([A-Z_]+)\}\}", lambda m: str(values.get(m.group(1), "")), text)
    sys.stdout.write(out)


def diff_lines(diff_path):
    """Map file path -> set of new-side line numbers inside diff hunks (incl. context)."""
    lines, current = {}, None
    hunk = re.compile(r"^@@ -\d+(?:,\d+)? \+(\d+)(?:,(\d+))? @@")
    for raw in open(diff_path, encoding="utf-8", errors="replace"):
        if raw.startswith("+++ "):
            p = raw[4:].strip()
            current = None if p == "/dev/null" else (p[2:] if p.startswith("b/") else p)
            if current:
                lines.setdefault(current, set())
            continue
        m = hunk.match(raw)
        if m and current:
            start, count = int(m.group(1)), int(m.group(2) or 1)
            lines[current].update(range(start, start + count))
    return lines


def build_review(structured_path, diff_path, meta_path):
    data, meta = load(structured_path), load(meta_path)
    valid = diff_lines(diff_path)
    limit = MAX_FINDINGS.get(meta.get("depth"), 10)
    findings = sorted(
        (f for f in data.get("findings", []) if isinstance(f, dict) and f.get("body")),
        key=lambda f: SEVERITY_ORDER.get(f.get("severity"), 9),
    )[:limit]

    inline, other = [], []
    for f in findings:
        path = str(f.get("path", "")).lstrip("./")
        line = f.get("line") if isinstance(f.get("line"), int) else 0
        label = f"**{f.get('severity', 'note')} · {f.get('axis', 'review')}**"
        if line > 0 and line in valid.get(path, set()):
            inline.append({"path": path, "line": line, "side": "RIGHT",
                           "body": f"{label}\n\n{clip(f['body'])}\n\n{MARK}"})
        else:
            where = f"`{path}:{line}`" if line > 0 else (f"`{path}`" if path else "general")
            other.append(f"- {label} ({where}): {clip(f['body'], 1500)}")

    mode_note = {"full": "Full review", "incremental": f"Incremental review of commits since `{meta.get('fixed_point', '')[:8]}`"}
    body = [f"### 🤖 {mode_note.get(meta.get('mode'), 'Review')}", "", clip(data.get("summary", ""), 3000)]
    if other:
        body += ["", "#### Findings not tied to a changed line", *other]
    body += ["", f"<sub>Automated review by vigilant-octo-triage · skill `{meta.get('skill')}` · depth `{meta.get('depth')}` · "
                 f"{len(inline)} inline comment(s). Reply to a comment and the agent will answer it on its next run.</sub>",
             f"<!-- vot:review sha={meta['head']} skill={meta.get('skill')} depth={meta.get('depth')} -->"]
    payload = {"commit_id": meta["head"], "event": "COMMENT", "body": "\n".join(body), "comments": inline}
    json.dump(payload, sys.stdout)


def build_replies(structured_path, state_path):
    data, state = load(structured_path), load(state_path)
    allowed = {c["comment_id"]: c for c in state.get("toAnswer", [])}
    owner_repo, num = state["repo"], state["number"]
    out = []
    for r in data.get("replies", []):
        target = allowed.get(r.get("comment_id"))
        if not target or not str(r.get("body", "")).strip():
            continue
        body = f"🤖 {clip(r['body'])}\n\n{MARK}"
        if target["kind"] == "thread":
            out.append({"endpoint": f"repos/{owner_repo}/pulls/{num}/comments/{target['reply_to']}/replies", "body": body})
        else:
            quote = "> " + clip(target["body"], 300).replace("\n", "\n> ")
            out.append({"endpoint": f"repos/{owner_repo}/issues/{num}/comments",
                        "body": f"{quote}\n\n{body}"})
    json.dump(out, sys.stdout)


if __name__ == "__main__":
    cmd, *args = sys.argv[1:] or ["help"]
    {"render": render, "build-review": build_review, "build-replies": build_replies}.get(
        cmd, lambda *a: sys.exit(__doc__))(*args)
