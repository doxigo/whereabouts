#!/usr/bin/env python3
"""Shrinks Natural Earth's 1:50m country outlines (public domain) into Resources/Countries.json.

    curl -O https://raw.githubusercontent.com/nvkelso/natural-earth-vector/master/geojson/ne_50m_admin_0_countries.geojson
    python3 Scripts/make-map.py ne_50m_admin_0_countries.geojson

A border two countries share is stored once, so neighbours always meet exactly. Points are hundredths
of a degree, each the step from the one before it. Land without an ISO code is listed under "-".
"""
import json
import math
import sys
from collections import Counter, defaultdict
from pathlib import Path

TOLERANCE = 0.015  # degrees; under a point at the closest zoom
SMALLEST = 0.004   # square degrees; smaller islands go, unless they are the whole country


def key(a, b):
    return (a, b) if a < b else (b, a)


def seamless(ring):
    """180° and -180° are the same line. Spelled one way, and with only its ends kept, the halves of Russia join up."""
    points = [(180 if abs(x) > 179.99 else x, y) for x, y in ring[:-1]]
    points = [p for a, p, b in zip(points[-1:] + points, points, points[1:] + points[:1])
              if p != a and not a[0] == p[0] == b[0] == 180]
    return points + points[:1]


def split(ring, junctions):
    """A closed ring cut where the countries along it change. An uncut one starts at its lowest point."""
    points = ring[:-1]
    cuts = [i for i, p in enumerate(points) if p in junctions] or [points.index(min(points))]
    return [(points[a:] + points[:b + 1]) if b <= a else points[a:b + 1] for a, b in zip(cuts, cuts[1:] + cuts[:1])]


def simplify(arc):
    """Douglas-Peucker. A closed arc is first halved at its farthest point."""
    squeeze = math.cos(math.radians(sum(p[1] for p in arc) / len(arc)))
    flat = [(x * squeeze, y) for x, y in arc]
    keep = {0, len(arc) - 1}
    if arc[0] == arc[-1]:
        keep.add(max(range(len(arc)), key=lambda i: math.dist(flat[i], flat[0])))
    ends = sorted(keep)
    todo = list(zip(ends, ends[1:]))
    while todo:
        a, b = todo.pop()
        if b - a < 2:
            continue
        (ax, ay), (bx, by) = flat[a], flat[b]
        length = math.hypot(bx - ax, by - ay)

        def off(i):
            x, y = flat[i]
            return abs((x - ax) * (by - ay) - (y - ay) * (bx - ax)) / length if length else math.hypot(x - ax, y - ay)
        far = max(range(a + 1, b), key=off)
        if off(far) > TOLERANCE:
            keep.add(far)
            todo += [(a, far), (far, b)]
    return [arc[i] for i in sorted(keep)]


def area(ring):
    return abs(sum(a[0] * b[1] - b[0] * a[1] for a, b in zip(ring, ring[1:]))) / 2 * math.cos(math.radians(ring[0][1]))


def inside(point, ring):
    x, y = point
    odd = False
    for (ax, ay), (bx, by) in zip(ring, ring[1:]):
        if (ay > y) != (by > y) and x < (bx - ax) * (y - ay) / (by - ay) + ax:
            odd = not odd
    return odd


def main():
    places = defaultdict(list)
    for feature in json.loads(Path(sys.argv[1]).read_text())["features"]:
        shape = feature["geometry"]
        code = feature["properties"]["ISO_A2_EH"]
        for polygon in [shape["coordinates"]] if shape["type"] == "Polygon" else shape["coordinates"]:
            rings = [seamless(ring) for ring in polygon]
            # The file goes by who holds Crimea; the app goes by ISO 3166, which has it in Ukraine.
            places["UA" if code == "RU" and inside((34.1, 45.3), rings[0]) else code].append(rings)
    for code, polygons in places.items():
        largest = max(polygons, key=lambda p: area(p[0]))
        places[code] = [p for p in polygons if p is largest or area(p[0]) >= SMALLEST]

    rings = [ring for polygons in places.values() for polygon in polygons for ring in polygon]
    meets = defaultdict(set)
    for ring in rings:
        points = ring[:-1]
        for before, point, after in zip(points[-1:] + points, points, points[1:] + points[:1]):
            meets[point].add(key(before, after))
    # A point where rings don't all run through the same two neighbours, or only some pass by.
    passes = Counter(p for ring in rings for p in ring[:-1])
    sides = Counter(key(a, b) for ring in rings for a, b in zip(ring, ring[1:]))
    junctions = {p for p, pairs in meets.items() if len(pairs) > 1}
    junctions |= {p for ring in rings for a, p, b in zip(ring[-2:-1] + ring, ring[:-1], ring[1:])
                  if sides[key(a, p)] != sides[key(p, b)] or passes[p] > 2}

    arcs, ids = [], {}

    def number(arc):
        arc = tuple(arc)
        if arc in ids:
            return ids[arc]
        if arc[::-1] in ids:
            return ~ids[arc[::-1]]
        ids[arc] = len(arcs)
        arcs.append(arc)
        return ids[arc]

    def join(rings):
        """The same rings without the lines a country shares with itself, which run both ways."""
        uses = Counter(max(i, ~i) for ring in rings for i in ring)
        starts = defaultdict(list)
        for i in (i for ring in rings for i in ring if uses[max(i, ~i)] == 1):
            arc = arcs[i] if i >= 0 else arcs[~i][::-1]
            starts[arc[0]].append((i, arc[-1]))
        joined = []
        while starts:
            first = at = next(iter(starts))
            ring = []
            while not ring or at != first:
                i, end = starts[at].pop()
                if not starts[at]:
                    del starts[at]
                ring.append(i)
                at = end
            joined.append(ring)
        return joined

    countries = defaultdict(list)
    for code, polygons in sorted(places.items()):
        numbered = [[number(arc) for arc in split(ring, junctions)] for polygon in polygons for ring in polygon]
        countries[code if len(code) == 2 and code.isalpha() else "-"] += join(numbered)

    def steps(arc):
        points = [(round(x * 100), round(y * 100)) for x, y in simplify(list(arc))]
        out = list(points[0])
        for (ax, ay), (bx, by) in zip(points, points[1:]):
            out += [bx - ax, by - ay]
        return out

    out = Path(__file__).resolve().parent.parent / "Resources" / "Countries.json"
    out.write_text(json.dumps({"arcs": [steps(a) for a in arcs], "countries": countries}, separators=(",", ":")))
    print(f"{out.name}: {len(countries) - 1} countries, {len(arcs)} lines, {out.stat().st_size:,} bytes")


if __name__ == "__main__":
    main()
