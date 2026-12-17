#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Print a Lua snippet with simple highlighting: the code card of a showcase scene.

    code.py FILE | code.py --text 'box = desk.region.left()' | code.py --watch FILE

Uses the terminal's 16 colors (comments 8, strings 2, numbers 3, keywords 5, desk.* 6), so a
hyprdesk palette recolors the card on the fly. Runs once (`once = true`): hyprdesk-run keeps
the output on screen. --watch keeps running and draws FILE again whenever it changes (the
caption of the layout tour: no new panel per step).
"""

import os
import re
import signal
import sys
import time

KEYWORDS = {"local", "function", "return", "end", "true", "false", "nil", "and", "or", "not", "if", "then", "for", "in", "do"}
TOKEN = re.compile(r"""
    (?P<comment>--.*$)
  | (?P<string>"[^"]*"|'[^']*')
  | (?P<number>\b\d+(?:\.\d+)?\b)
  | (?P<desk>\bdesk(?:\.[A-Za-z_]+)+)
  | (?P<word>\b[A-Za-z_]\w*\b)
""", re.X)
COLOR = {"comment": "\033[90m", "string": "\033[32m", "number": "\033[33m", "keyword": "\033[35m", "desk": "\033[36m"}
RESET = "\033[39m"


def paint(line):
    out, pos = [], 0
    for m in TOKEN.finditer(line):
        kind = m.lastgroup
        if kind == "word":
            kind = "keyword" if m.group() in KEYWORDS else None
        out.append(line[pos:m.start()])
        out.append(COLOR[kind] + m.group() + RESET if kind else m.group())
        pos = m.end()
    out.append(line[pos:])
    return "".join(out)


def show(text):
    lines = [ln for ln in text.rstrip("\n").split("\n") if not ln.startswith("-- SPDX")]
    # no newline after the last line: the panel must not scroll
    sys.stdout.write("\033[?25l\033[2J\033[H" + "\r\n".join(paint(ln) for ln in lines))
    sys.stdout.flush()


def read(path):
    try:
        with open(path, encoding="utf-8") as f:
            return f.read()
    except OSError:
        return ""


def watch(path):
    """Redraw when the file changes (a cheap stat five times a second) or the panel resizes."""
    last = None
    redraw = False

    def on_winch(*_):
        nonlocal redraw
        redraw = True

    signal.signal(signal.SIGWINCH, on_winch)
    while True:
        try:
            st = os.stat(path)
            key = (st.st_mtime_ns, st.st_size)
        except OSError:
            key = None
        if key != last or redraw:
            last, redraw = key, False
            show(read(path))
        time.sleep(0.2)


def main():
    args = sys.argv[1:]
    if len(args) == 2 and args[0] == "--text":
        show(args[1])
    elif len(args) == 2 and args[0] == "--watch":
        watch(args[1])
    elif len(args) == 1:
        show(read(args[0]))
    else:
        sys.exit("usage: code.py FILE | code.py --text CODE | code.py --watch FILE")


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        pass
