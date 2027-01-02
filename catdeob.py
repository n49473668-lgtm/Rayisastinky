#!/usr/bin/env python3
"""
catdeob.py — deobfuscator for minified Luau (CATVAPE bedwars.luau style).

What it does:
  1. Tokenizes (handles strings, long strings, backticks, comments)
  2. Pretty-prints with indentation
  3. Renames the top-level single-letter imports (a=math, v=game, etc.)
  4. Renames locals whose RHS is a bare known name or :GetService("X")
     within a limited window after the declaration (avoids cross-scope leaks)
  5. Writes a feature index of Modules/... paths found

Usage:
  python3 catdeob.py input.luau -o output.luau
"""
import argparse
import re
import sys
from collections import defaultdict

IMPORTS = {
    "a": "math", "b": "table", "c": "string", "d": "task", "e": "os",
    "f": "bit32", "g": "buffer", "h": "coroutine", "i": "debug",
    "j": "Vector2", "k": "Vector3", "l": "CFrame", "m": "Color3",
    "n": "UDim", "o": "UDim2", "p": "Instance", "q": "Enum",
    "r": "Ray", "s": "RaycastParams", "t": "TweenInfo", "u": "Random",
    "v": "game", "w": "workspace", "x": "typeof", "y": "type",
    "z": "tostring", "A": "tonumber", "B": "pcall", "C": "select",
    "D": "rawget", "E": "next", "F": "tick", "G": "warn",
    "H": "assert", "I": "shared", "J": "setmetatable",
}

KEYWORDS = {
    "and", "break", "do", "else", "elseif", "end", "false", "for",
    "function", "goto", "if", "in", "local", "nil", "not", "or",
    "repeat", "return", "then", "true", "until", "while", "continue",
}

PROPAGATE = set(IMPORTS.values()) | {
    "Players", "LocalPlayer", "Character", "Humanoid", "HumanoidRootPart",
    "RunService", "UserInputService", "Camera", "ReplicatedStorage",
    "TweenService", "HttpService", "CollectionService", "Teams",
    "Lighting", "StarterGui", "CoreGui",
}

def tokenize(src: str):
    i, n = 0, len(src)
    out = []
    while i < n:
        c = src[i]
        # line comment
        if c == "-" and i + 1 < n and src[i + 1] == "-":
            j = src.find("\n", i)
            if j == -1:
                out.append(("cmt", src[i:]))
                break
            out.append(("cmt", src[i:j]))
            i = j
            continue
        # backtick string
        if c == "`":
            j = i + 1
            while j < n and src[j] != "`":
                if src[j] == "\\":
                    j += 2
                    continue
                j += 1
            j = min(j + 1, n)
            out.append(("str", src[i:j]))
            i = j
            continue
        # quoted string
        if c in ("'", '"'):
            j = i + 1
            while j < n:
                if src[j] == "\\":
                    j += 2
                    continue
                if src[j] == c:
                    j += 1
                    break
                j += 1
            out.append(("str", src[i:j]))
            i = j
            continue
        # long string [[ ]] or [=[ ]=]
        if c == "[" and i + 1 < n and src[i + 1] in ("=", "["):
            j = i + 1
            eq = 0
            while j < n and src[j] == "=":
                eq += 1
                j += 1
            if j < n and src[j] == "[":
                close = "]" + "=" * eq + "]"
                k = src.find(close, j + 1)
                if k != -1:
                    out.append(("str", src[i:k + len(close)]))
                    i = k + len(close)
                    continue
        if c.isspace():
            i += 1
            continue
        if c.isdigit() or (c == "." and i + 1 < n and src[i + 1].isdigit()):
            j = i + 1
            while j < n and (src[j].isalnum() or src[j] in ".xX_"):
                j += 1
            out.append(("num", src[i:j]))
            i = j
            continue
        if c.isalpha() or c == "_":
            j = i + 1
            while j < n and (src[j].isalnum() or src[j] == "_"):
                j += 1
            out.append(("id", src[i:j]))
            i = j
            continue
        two = src[i:i + 2]
        three = src[i:i + 3]
        if three == "...":
            out.append(("op", "..."))
            i += 3
            continue
        if two in ("..", "==", "~=", "<=", ">=", "//"):
            out.append(("op", two))
            i += 2
            continue
        out.append(("sym", c))
        i += 1
    return out

def clean(s):
    s = re.sub(r"[^A-Za-z0-9_]", "", s)
    if not s or not (s[0].isalpha() or s[0] == "_"):
        return None
    if s in KEYWORDS:
        return None
    return s[:28]

def infer(tokens, start):
    if start >= len(tokens):
        return None
    k, v = tokens[start]
    nxt = tokens[start + 1] if start + 1 < len(tokens) else None
    # bare identifier
    if k == "id" and (nxt is None or nxt[0] != "sym" or nxt[1] not in (".", ":")):
        name = IMPORTS.get(v, v)
        if name in PROPAGATE:
            return name
        if len(name) > 3 and name[0].isupper():
            return name
        return None
    # id:Method("Name") or id.Method("Name")
    if k == "id" and nxt and nxt[0] == "sym" and nxt[1] in (":", ".") and start + 4 < len(tokens):
        method = tokens[start + 2]
        if method[0] == "id" and method[1] in (
            "GetService", "FindFirstChild", "WaitForChild", "FindFirstChildOfClass"
        ):
            for j in range(start + 3, min(start + 8, len(tokens))):
                if tokens[j][0] == "str":
                    return clean(tokens[j][1][1:-1])
    return None

def build_windows(tokens, window=500):
    windows = []
    used = defaultdict(int)
    i, n = 0, len(tokens)
    while i < n:
        if tokens[i] == ("id", "local") and i + 1 < n and tokens[i + 1][0] == "id":
            names = []
            j = i + 1
            while j < n and tokens[j][0] == "id" and tokens[j][1] not in KEYWORDS:
                names.append((j, tokens[j][1]))
                j += 1
                if j < n and tokens[j] == ("sym", ","):
                    j += 1
                else:
                    break
            eq = None
            for k in range(j, min(j + 6, n)):
                if tokens[k] == ("sym", "="):
                    eq = k
                    break
            if eq is not None and len(names) == 1:
                tok_i, orig = names[0]
                if 1 <= len(orig) <= 3 and orig not in IMPORTS and orig not in KEYWORDS:
                    inferred = infer(tokens, eq + 1)
                    if inferred and inferred != orig and inferred not in KEYWORDS:
                        used[inferred] += 1
                        new = inferred if used[inferred] == 1 else f"{inferred}_{used[inferred]}"
                        end = min(n, tok_i + window)
                        depth = 0
                        for k in range(tok_i, end):
                            if tokens[k][0] == "id" and tokens[k][1] in ("function", "do", "then"):
                                depth += 1
                            elif tokens[k] == ("id", "end"):
                                if depth == 0:
                                    end = k
                                    break
                                depth -= 1
                        windows.append((tok_i, end, orig, new))
            i = j
            continue
        i += 1
    return windows

def emit(tokens, windows):
    # index windows by start for faster lookup
    by_start = defaultdict(list)
    for w in windows:
        by_start[w[0]].append(w)
    active = []  # (end, orig, new)
    lines, buf = [], []
    indent, col, prev = 0, 0, None

    def flush():
        nonlocal buf, col
        if buf:
            lines.append("    " * indent + "".join(buf).rstrip())
            buf = []
            col = 0

    def put(s):
        nonlocal col
        buf.append(s)
        col += len(s)

    def sp(p, c):
        if not p:
            return False
        pk, pv = p
        ck, cv = c
        if pk == "id" and ck == "id":
            return True
        if pk == "id" and ck == "op":
            return True
        if pk == "op" and ck in ("id", "num", "str"):
            return True
        if pk == "num" and ck == "id":
            return True
        if pk == "sym" and pv in (")", "}") and ck == "id":
            return True
        if pk == "id" and cv == "=":
            return True
        if pk == "sym" and pv == "=" and ck in ("id", "num", "str"):
            return True
        if pk == "sym" and pv == "," and ck in ("id", "num", "str"):
            return True
        return False

    for i, (kind, val) in enumerate(tokens):
        # activate windows that start here
        if i in by_start:
            for w in by_start[i]:
                active.append((w[1], w[2], w[3]))
        # drop expired
        active = [a for a in active if a[0] > i]

        if kind == "cmt":
            flush()
            lines.append("    " * indent + val)
            prev = None
            continue

        display = val
        if kind == "id":
            if val in IMPORTS:
                display = IMPORTS[val]
            else:
                for end, orig, new in active:
                    if val == orig:
                        display = new
                        break

        if kind == "id" and val in ("end", "else", "elseif", "until"):
            flush()
            indent = max(0, indent - 1)

        if col > 100 and kind == "sym" and val == ",":
            put(",")
            flush()
            prev = (kind, display)
            continue

        if sp(prev, (kind, display)):
            put(" ")
        put(display)

        if kind == "id" and val in ("then", "do", "else", "repeat"):
            flush()
            indent += 1
        elif kind == "sym" and val == ";":
            flush()
        elif kind == "id" and val == "end":
            flush()
        prev = (kind, display)

    flush()
    return "\n".join(lines)

def feature_index(text):
    paths = []
    seen = set()
    for m in re.finditer(r"Modules/[A-Za-z0-9_/]+", text):
        p = m.group(0)
        if p not in seen:
            seen.add(p)
            paths.append(p)
    return paths

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("input")
    ap.add_argument("-o", "--output", default="deobf.luau")
    ap.add_argument("--index", default="features.txt")
    args = ap.parse_args()

    print(f"[*] reading {args.input}", file=sys.stderr)
    src = open(args.input, encoding="utf-8", errors="replace").read()
    print(f"[*] {len(src)} bytes", file=sys.stderr)

    print("[*] tokenizing", file=sys.stderr)
    toks = tokenize(src)
    print(f"[*] {len(toks)} tokens", file=sys.stderr)

    print("[*] building rename windows", file=sys.stderr)
    wins = build_windows(toks)
    print(f"[*] {len(wins)} renames", file=sys.stderr)

    print("[*] emitting", file=sys.stderr)
    out = emit(toks, wins)
    open(args.output, "w", encoding="utf-8").write(out)
    print(f"[*] wrote {args.output} ({out.count(chr(10))} lines)", file=sys.stderr)

    idx = feature_index(out)
    open(args.index, "w").write("\n".join(idx))
    print(f"[*] wrote {args.index} ({len(idx)} paths)", file=sys.stderr)

if __name__ == "__main__":
    main()
