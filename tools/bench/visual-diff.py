#!/usr/bin/env python3
"""Pixel diff of the bench's fixed-state screenshots against a baseline.

  tools/bench/visual-diff.py <base-shots-dir> <new-shots-dir> [<out-dir>]

For every osk-desk-bench-<state>.png present on both sides: the share of
pixels whose largest channel difference exceeds a tolerance (anti-aliasing
and text hinting jitter stay below it), and, when anything changed, a diff
image (changed pixels in magenta over a dimmed candidate) in <out-dir> for
a human or an agent to look at. A size change is reported as such: it is a
layout change, never noise. Prints one JSON object.
"""

import json
import os
import sys

from PIL import Image, ImageChops

TOLERANCE = 24      # 0..255, per channel
STATES_PREFIX = "osk-desk-bench-"


def compare(a_path, b_path, out_path):
    a = Image.open(a_path).convert("RGB")
    b = Image.open(b_path).convert("RGB")
    if a.size != b.size:
        return {"size_base": a.size, "size_new": b.size, "changed_pct": 100.0}
    diff = ImageChops.difference(a, b)
    channels = diff.split()
    biggest = ImageChops.lighter(ImageChops.lighter(channels[0], channels[1]),
                                 channels[2])
    mask = biggest.point(lambda v: 255 if v > TOLERANCE else 0)
    changed = mask.histogram()[255]
    total = a.size[0] * a.size[1]
    result = {"size": a.size, "changed_px": changed,
              "changed_pct": round(100.0 * changed / total, 3)}
    if changed and out_path:
        dim = Image.blend(b, Image.new("RGB", b.size, (0, 0, 0)), 0.6)
        dim.paste(Image.new("RGB", b.size, (255, 0, 255)), mask=mask)
        dim.save(out_path)
        result["diff_image"] = out_path
        box = mask.getbbox()
        result["changed_box"] = box
    return result


def main():
    if len(sys.argv) < 3:
        print(__doc__, file=sys.stderr)
        sys.exit(2)
    base, new = sys.argv[1], sys.argv[2]
    out = sys.argv[3] if len(sys.argv) > 3 else None
    if out:
        os.makedirs(out, exist_ok=True)
    report = {}
    names = sorted(n for n in os.listdir(new)
                   if n.startswith(STATES_PREFIX) and n.endswith(".png"))
    for name in names:
        state = name[len(STATES_PREFIX):-4]
        a = os.path.join(base, name)
        if not os.path.exists(a):
            report[state] = {"missing_in_base": True}
            continue
        report[state] = compare(a, os.path.join(new, name),
                                os.path.join(out, f"diff-{state}.png") if out else None)
    for name in sorted(os.listdir(base)):
        state = name[len(STATES_PREFIX):-4]
        if name.startswith(STATES_PREFIX) and state not in report:
            report[state] = {"missing_in_new": True}
    json.dump(report, sys.stdout, indent=1, default=list)
    print()


if __name__ == "__main__":
    main()
