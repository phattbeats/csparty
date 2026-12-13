#!/usr/bin/env python3
"""Builds sprites/csp/map_backdrop.spr (PHA-4096): one solid dark frame the plugin lays under the whole board while the
map overlay is up.

Why: the overhead map camera sits outside the world, so the screen beyond the map's edges sees no surface at all and
nothing is drawn there. The engine doesn't clear the screen between frames (gl_clear 0), so those bands kept whatever
an earlier frame left in them: black in desktop Chrome, which clears the canvas for us, but old frames of the street
view on phones (r_scene_scale renders into a buffer nobody clears) and in browsers that rotate their buffers, where
it flickered between them. With the backdrop every pixel is drawn every frame.

GoldSrc sprite v2, "parallel" (always faces the camera, which looks straight down), SPR_NORMAL (opaque), one 128 px
frame of a single colour. 128 px because an entity's scale goes over the network as 8.8 fixed point (max 256): the
plugin needs about 5x the camera height across, up to ~6500 units of depth. No PIL needed.

usage: build_backdrop.py <outdir>      (writes <outdir>/map_backdrop.spr)
"""
import math, os, struct, sys

S = 128
COLOUR = (18, 20, 17)   # the page background (index.html --bg #121411), so the bands match the letterbox around the canvas

def main():
    outdir = sys.argv[1]
    os.makedirs(outdir, exist_ok=True)
    # header: ident, version, type (2 = parallel), texFormat (0 = normal), radius, w, h, frames, beamlen, synctype
    out = struct.pack("<4siiifiiifi", b"IDSP", 2, 2, 0, math.hypot(S / 2, S / 2), S, S, 1, 0.0, 0)
    out += struct.pack("<h", 256) + bytes(COLOUR) + bytes(255 * 3)
    out += struct.pack("<iiiii", 0, -S // 2, S // 2, S, S) + bytes(S * S)   # frame type 0 (single), origin, size; every pixel palette 0
    path = os.path.join(outdir, "map_backdrop.spr")
    open(path, "wb").write(out)
    print(path, len(out), "bytes")

if __name__ == "__main__":
    main()
