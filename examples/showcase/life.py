#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Conway's Game of Life for a hyprdesk term element.

    life.py [--seed PICTURE] [--fps 8] [--reseed 600]

The field fills the terminal; every character holds two cells (half blocks), so the panel
stays transparent between them. A PICTURE (needs ImageMagick) is the first generation: its
bright pixels come alive — the Hyprland logo melts into gliders, then grows back every
`--reseed` generations or when the field settles. Without a picture: a random soup.

Colors are the terminal's 16 (cells age: bright magenta → magenta → blue → cyan), so a
hyprdesk palette recolors the field on the fly. Pausing is free: hyprdesk freezes the
process (SIGSTOP), nothing here keeps time.
"""

import argparse
import random
import shutil
import signal
import subprocess
import sys
import time
from collections import Counter
from itertools import chain

AGE_COLORS = ((1, "\033[95m"), (4, "\033[35m"), (12, "\033[34m"), (10**9, "\033[36m"))


def color_of(age):
    for limit, code in AGE_COLORS:
        if age < limit:
            return code
    return AGE_COLORS[-1][1]


class Life:
    def __init__(self, cols, rows, seed):
        self.cols, self.rows = cols, rows
        self.w, self.h = cols, rows * 2
        self.seed = seed
        w, h = self.w, self.h
        # neighbours of every cell on a torus, computed once: a generation is then a Counter
        self.nbrs = []
        for y in range(h):
            for x in range(w):
                self.nbrs.append(tuple(((y + dy) % h) * w + (x + dx) % w
                                       for dy in (-1, 0, 1) for dx in (-1, 0, 1) if dx or dy))
        self.age = {}
        self.history = []
        self.gen = 0

    def picture(self):
        """Bright pixels of the seed picture, scaled into the field (ImageMagick → PBM)."""
        if not self.seed or not shutil.which("magick"):
            return None
        try:
            pbm = subprocess.run(
                ["magick", self.seed, "-background", "black", "-alpha", "remove", "-colorspace", "gray",
                 "-resize", f"{self.w}x{self.h}", "-gravity", "center", "-extent", f"{self.w}x{self.h}",
                 "-threshold", "35%", "-negate", "pbm:-"],
                capture_output=True, check=True, timeout=10).stdout
        except (OSError, subprocess.SubprocessError):
            return None
        # P4: magic, width, height, then rows of bits (1 = black = the negated bright pixels)
        parts = pbm.split(maxsplit=3)
        w, h, bits = int(parts[1]), int(parts[2]), parts[3]
        stride = (w + 7) // 8
        live = set()
        for y in range(min(h, self.h)):
            row = bits[y * stride:(y + 1) * stride]
            for x in range(min(w, self.w)):
                if row[x // 8] & (0x80 >> (x % 8)):
                    live.add(y * self.w + x)
        return live or None

    def reset(self, use_picture):
        live = self.picture() if use_picture else None
        if live is None:
            n = self.w * self.h
            live = set(random.sample(range(n), n // 5))
        self.age = dict.fromkeys(live, 0)
        self.history.clear()
        self.gen = 0

    def step(self):
        age = self.age
        counts = Counter(chain.from_iterable(self.nbrs[i] for i in age))
        self.age = {i: (age[i] + 1 if i in age else 0)
                    for i, c in counts.items() if c == 3 or (c == 2 and i in age)}
        self.gen += 1
        key = hash(frozenset(self.age))
        self.history.append(key)
        if len(self.history) > 12:
            self.history.pop(0)
        # settled: empty, still, or blinking with a short period
        return not self.age or self.history.count(key) > 2

    def frame(self):
        w, age = self.w, self.age
        out = ["\033[H"]
        last = None
        for r in range(self.rows):
            top, bottom = 2 * r * w, (2 * r + 1) * w
            if r:
                out.append("\r\n")
            for x in range(self.cols):
                a, b = age.get(top + x), age.get(bottom + x)
                if a is None and b is None:
                    out.append(" ")
                    continue
                if a is not None and b is not None:
                    ch, n = "█", min(a, b)
                elif a is not None:
                    ch, n = "▀", a
                else:
                    ch, n = "▄", b
                code = color_of(n)
                if code != last:
                    out.append(code)
                    last = code
                out.append(ch)
        return "".join(out)


def main():
    ap = argparse.ArgumentParser(description="Conway's Game of Life for a hyprdesk term element.")
    ap.add_argument("--seed", help="picture for the first generation (ImageMagick)")
    ap.add_argument("--fps", type=float, default=8)
    ap.add_argument("--reseed", type=int, default=600, help="grow the picture back after N generations")
    ap.add_argument("--hold", type=float, default=2.0, help="seconds the picture stays before it comes alive")
    o = ap.parse_args()

    resized = True

    def on_winch(*_):
        nonlocal resized
        resized = True

    signal.signal(signal.SIGWINCH, on_winch)
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))
    sys.stdout.write("\033[?25l")
    rounds = 0
    period = 1 / o.fps
    life = Life(1, 1, None)
    hold = 0
    while True:
        if resized:
            resized = False
            cols, rows = shutil.get_terminal_size((80, 24))
            life = Life(max(cols, 4), max(rows, 2), o.seed)
            life.reset(True)
            hold = int(o.hold * o.fps)
            sys.stdout.write("\033[2J")
        t0 = time.monotonic()
        sys.stdout.write(life.frame())
        sys.stdout.flush()
        if hold > 0:
            hold -= 1  # let the picture be seen before it melts
        elif life.step() or life.gen >= o.reseed:
            rounds += 1
            picture = rounds % 2 == 0  # the picture, then a random soup, and again
            life.reset(picture)
            hold = int(o.hold * o.fps) if picture else 0
        time.sleep(max(0.0, period - (time.monotonic() - t0)))


if __name__ == "__main__":
    try:
        main()
    except (KeyboardInterrupt, BrokenPipeError):
        pass
