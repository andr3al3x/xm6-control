#!/usr/bin/env python3
"""Lightweight zero-dependency Swift file-size & cyclomatic complexity gate."""

from __future__ import annotations

import pathlib
import re
import sys
from dataclasses import dataclass

MAX_FILE_LINES = 500
MAX_FUNC_LINES = 120
MAX_CYCLOMATIC_COMPLEXITY = 22

FUNC_DECL_RE = re.compile(
    r"^\s*(?:(?:public|internal|private|fileprivate|open|static|class|final|override|mutating|nonmutating|nonisolated|@objc|@MainActor)\s+)*"
    r"(func\s+[A-Za-z_][A-Za-z0-9_]*|init\??\s*\()"
)
DECISION_RE = re.compile(
    r"\b(?:if|guard|for|while|case|catch)\b|&&|\|\||\?\s*[^:?.\s]"
)


@dataclass
class FuncMetric:
    file: str
    name: str
    start_line: int
    lines: int
    complexity: int


def strip_comments_and_strings(source: str) -> list[str]:
    """Replace string literals and comments with spaces while preserving line count."""
    out: list[str] = []
    i = 0
    n = len(source)
    in_string = False
    in_line_comment = False
    block_depth = 0

    while i < n:
        ch = source[i]
        nxt = source[i + 1] if i + 1 < n else ""

        if in_line_comment:
            if ch == "\n":
                in_line_comment = False
                out.append("\n")
            else:
                out.append(" ")
            i += 1
        elif block_depth > 0:
            if ch == "/" and nxt == "*":
                block_depth += 1
                out.extend((" ", " "))
                i += 2
            elif ch == "*" and nxt == "/":
                block_depth -= 1
                out.extend((" ", " "))
                i += 2
            elif ch == "\n":
                out.append("\n")
                i += 1
            else:
                out.append(" ")
                i += 1
        elif in_string:
            if ch == "\\" and i + 1 < n:
                out.extend((" ", " "))
                i += 2
            elif ch == '"':
                in_string = False
                out.append(" ")
                i += 1
            elif ch == "\n":
                out.append("\n")
                i += 1
            else:
                out.append(" ")
                i += 1
        else:
            if ch == "/" and nxt == "/":
                in_line_comment = True
                out.extend((" ", " "))
                i += 2
            elif ch == "/" and nxt == "*":
                block_depth = 1
                out.extend((" ", " "))
                i += 2
            elif ch == '"':
                in_string = True
                out.append(" ")
                i += 1
            else:
                out.append(ch)
                i += 1

    return "".join(out).splitlines()


def analyze_file(path: pathlib.Path, root: pathlib.Path) -> tuple[int, list[FuncMetric]]:
    raw = path.read_text(encoding="utf-8")
    clean_lines = strip_comments_and_strings(raw)
    rel = str(path.relative_to(root))
    metrics: list[FuncMetric] = []

    i = 0
    total = len(clean_lines)
    while i < total:
        line = clean_lines[i]
        match = FUNC_DECL_RE.match(line)
        if not match:
            i += 1
            continue

        name = match.group(1).strip().rstrip("(")
        start_idx = i
        # Find opening brace of the function body
        brace_depth = 0
        found_open = False
        j = i
        while j < total:
            for ch in clean_lines[j]:
                if ch == "{":
                    brace_depth += 1
                    found_open = True
                elif ch == "}":
                    brace_depth -= 1
            if found_open and brace_depth <= 0:
                break
            # Protocol requirement without a body
            if not found_open and j > start_idx + 6:
                break
            j += 1

        if found_open and brace_depth == 0:
            body = clean_lines[start_idx : j + 1]
            decision_points = sum(len(DECISION_RE.findall(l)) for l in body)
            metrics.append(
                FuncMetric(
                    file=rel,
                    name=name,
                    start_line=start_idx + 1,
                    lines=len(body),
                    complexity=1 + decision_points,
                )
            )
            i = j + 1
        else:
            i += 1

    return total, metrics


def main() -> int:
    root = pathlib.Path(__file__).resolve().parent.parent
    sources_dir = root / "Sources"
    swift_files = sorted(sources_dir.rglob("*.swift"))

    failures: list[str] = []
    all_metrics: list[FuncMetric] = []

    for path in swift_files:
        line_count, metrics = analyze_file(path, root)
        all_metrics.extend(metrics)
        rel = str(path.relative_to(root))
        if line_count > MAX_FILE_LINES:
            failures.append(f"FILE TOO LONG: {rel} ({line_count} > {MAX_FILE_LINES} lines)")

        for m in metrics:
            if m.lines > MAX_FUNC_LINES:
                failures.append(
                    f"FUNC TOO LONG: {m.file}:{m.start_line} {m.name} ({m.lines} > {MAX_FUNC_LINES} lines)"
                )
            if m.complexity > MAX_CYCLOMATIC_COMPLEXITY:
                failures.append(
                    f"HIGH COMPLEXITY: {m.file}:{m.start_line} {m.name} (CC={m.complexity} > {MAX_CYCLOMATIC_COMPLEXITY})"
                )

    top = sorted(all_metrics, key=lambda m: (m.complexity, m.lines), reverse=True)[:5]
    print(f"Analyzed {len(swift_files)} Swift files, {len(all_metrics)} functions.")
    print("Top functions by cyclomatic complexity:")
    for m in top:
        print(f"  CC={m.complexity:<2d}  lines={m.lines:<3d}  {m.file}:{m.start_line} ({m.name})")

    if failures:
        print("\nComplexity / size violations:", file=sys.stderr)
        for item in failures:
            print(f"  - {item}", file=sys.stderr)
        return 1

    print("Complexity & size checks passed.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
