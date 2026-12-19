#!/usr/bin/env python3
"""Write one drawing of the app icon for every colour in palettes.tsv: light and dark, in both icon shapes.

    palettes.py <lectern.svg> <palettes.tsv> <out folder>
        <out>/11/<id>-light.svg   <out>/11/<id>-dark.svg    the tile of macOS 11 to 15
        <out>/26/<id>-light.svg   <out>/26/<id>-dark.svg    the rounder tile of macOS 26 and later, with its glass edge

lectern.svg names its colours once, as XML entities at the top; this swaps the values in that block.
Standard library only, so make_icon.sh can run it with the system's python3.
"""
import os
import re
import sys

WHITE = "#FFFFFF"
DARK_TILE = ("#2F2F33", "#101012")

# The tile macOS 26 and later cut every icon to: the same 824 px square, corners of radius 214 where
# macOS 11 to 15 have 185.4. Measured on an icon drawn by macOS 27.2; the path is SwiftUI's
# RoundedRectangle(cornerRadius: 214, style: .continuous) in that square.
SHAPE_26 = ("M924.00,512.00 L924.00,596.87 C924.00,691.06 924.00,738.16 907.97,788.86 C887.82,844.22 844.22,887.82 788.86,907.97 "
            "C738.16,924.00 691.06,924.00 596.87,924.00 L427.13,924.00 C332.94,924.00 285.84,924.00 235.14,907.97 "
            "C179.78,887.82 136.18,844.22 116.03,788.86 C100.00,738.16 100.00,691.06 100.00,596.87 L100.00,427.13 "
            "C100.00,332.94 100.00,285.84 116.03,235.14 C136.18,179.78 179.78,136.18 235.14,116.03 "
            "C285.84,100.00 332.94,100.00 427.13,100.00 L596.87,100.00 C691.06,100.00 738.16,100.00 788.86,116.03 "
            "C844.22,136.18 887.82,179.78 907.97,235.14 C924.00,285.84 924.00,332.94 924.00,427.13 Z")
# What surrounds the tile there, measured on the same icon: a wider, fainter shadow, and the glass edge.
TILE_26 = {"shape": SHAPE_26, "dropY": "8", "dropBlur": "16", "dropA": "0.25", "edge": "1"}


def mix(a, b, t):
    """The colour t of the way from a to b."""
    a, b = a.lstrip("#"), b.lstrip("#")
    return "#" + "".join("%02X" % round(int(a[i:i + 2], 16) * (1 - t) + int(b[i:i + 2], 16) * t) for i in (0, 2, 4))


def brighter(colour, by):
    """The colour with `by` (0 to 255) of light added to it, as macOS adds the light of an icon's glass edge."""
    c = colour.lstrip("#")
    return "#" + "".join("%02X" % min(255, int(c[i:i + 2], 16) + by) for i in (0, 2, 4))


def edge(top, bottom, glow):
    """The lights of the tile's glass edge, for a tile of these colours. The amounts are measured on icons drawn
    by macOS 27.2: about 170 at the very top edge, 60 a few pixels in, and 120 along the bottom edge."""
    lit = mix(top, WHITE, glow)   # the top of the tile with the drawing's own light from above
    return {"edgeHot": brighter(lit, 170), "edgeTop": brighter(lit, 60), "edgeBottom": brighter(bottom, 120)}


def light(top, bottom, cast):
    """White glass on a tile of the colour. The shadows take a deep tint of the tile."""
    values = {"tileTop": top, "tileBottom": bottom, "cast": cast}
    values.update(edge(top, bottom, 0.14))
    return values


def dark(bright, deep):
    """As Apple's dark icons: a near-black tile, and the lectern in the colour itself."""
    values = edge(DARK_TILE[0], DARK_TILE[1], 0.07)
    values.update(_dark(bright, deep))
    return values


def _dark(bright, deep):
    return {
        "tileTop": DARK_TILE[0], "tileBottom": DARK_TILE[1], "glow": "0.07",
        "deskTop": mix(bright, WHITE, .38), "deskTopA": "1", "deskBottom": mix(bright, WHITE, .06), "deskBottomA": "0.98",
        "columnTop": bright, "columnTopA": "0.84", "columnBottom": deep, "columnBottomA": "0.58",
        "baseTop": mix(bright, deep, .10), "baseTopA": "0.99", "baseBottom": mix(bright, deep, .55), "baseBottomA": "0.94",
        "rim": mix(bright, WHITE, .62),
        "cast": "#000000", "shadeA": "0.42", "groundA": "0.60",
    }


def palettes(path):
    """The rows of palettes.tsv: (id, name, light top, light bottom, light shadow, dark bright, dark deep)."""
    rows = []
    for line in open(path, encoding="utf-8"):
        if line.strip() and not line.startswith("#"):
            row = line.rstrip("\n").split("\t")
            if len(row) != 7:
                sys.exit("palettes.tsv: 7 tab-separated columns expected, got %d: %r" % (len(row), line))
            rows.append(row)
    return rows


BLOCK = re.compile(r"<!DOCTYPE svg \[.*?\]>", re.S)
ENTITY = re.compile(r'<!ENTITY (\w+) "([^"]*)">')


def drawing(template, values):
    """The template with these entity values in place of its own. Unknown names are a mistake here, not in the SVG."""
    block = BLOCK.search(template).group(0)
    known = dict(ENTITY.findall(block))
    unknown = set(values) - set(known)
    if unknown:
        sys.exit("lectern.svg has no entity named: " + ", ".join(sorted(unknown)))
    known.update(values)
    new = "<!DOCTYPE svg [\n" + "".join('  <!ENTITY %s "%s">\n' % kv for kv in known.items()) + "]>"
    return template.replace(block, new)


def main(svg, tsv, out):
    template = open(svg, encoding="utf-8").read()
    for shape, tile in (("11", {}), ("26", TILE_26)):
        os.makedirs(os.path.join(out, shape), exist_ok=True)
        for pid, _name, top, bottom, cast, bright, deep in palettes(tsv):
            for look, colours in (("light", light(top, bottom, cast)), ("dark", dark(bright, deep))):
                values = dict(colours)
                values.update(tile)
                with open(os.path.join(out, shape, "%s-%s.svg" % (pid, look)), "w", encoding="utf-8") as f:
                    f.write(drawing(template, values))


if __name__ == "__main__":
    if len(sys.argv) != 4:
        sys.exit(__doc__)
    main(*sys.argv[1:])
