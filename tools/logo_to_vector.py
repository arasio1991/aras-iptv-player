#!/usr/bin/env python3
"""Convert Aras-IPTV-Logo.svg (512x512) into Android vector drawables.

Outputs (all text, pushable via github push-files):
  - android/app/src/main/res/drawable/tv_banner.xml
      320x180 viewport, logo triangle large and centered on #0F0C29.
  - android/app/src/main/res/drawable/ic_launcher_foreground.xml
      108x108 viewport, triangle only (adaptive-icon foreground).
  - android/app/src/main/res/mipmap-anydpi-v26/ic_launcher.xml
  - android/app/src/main/res/values/colors.xml

The SVG's blurred shadow strokes are skipped (VectorDrawable has no
blur filters); the three ribbon bands keep their linear gradients via
the standard <aapt:attr name="android:fillColor"> pattern.

Run: python3 tools/logo_to_vector.py
"""
import re
import os

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

TRIANGLE = ("M140.2 112.3 L373.9 236.8 A22 22 0 0 1 374.1 275.6 "
            "L140.5 403 A26 26 0 0 1 102 380.2 L102 135.3 "
            "A26 26 0 0 1 140.2 112.3 Z")
# (path data, gradient stops, gradient mid-Y in SVG coords)
BANDS = [
    ("M102 92 L410 256 C300 215 200 260 102 235 Z",
     [("0", "#B11C5E"), ("0.55", "#D90E5D"), ("1", "#FF005E")], 176),
    ("M102 235 C200 260 300 215 410 256 C310 300 210 290 102 305 Z",
     [("0", "#F35049"), ("0.6", "#FF2E63"), ("1", "#FF005E")], 260),
    ("M102 305 C210 290 310 300 410 256 L102 424 Z",
     [("0", "#FEBE07"), ("0.55", "#FF7D32"), ("1", "#FF005E")], 340),
]
# Triangle centre in SVG coords (bbox x 102..374.1, y 112.3..403).
CX, CY = 238.05, 257.65

TOKEN = re.compile(r"([MLCAZ])|(-?\d*\.?\d+)")


def parse(d):
    """Yield (cmd, [params]) from SVG path data (absolute cmds only)."""
    cmds = []
    cur = None
    for m in TOKEN.finditer(d):
        if m.group(1):
            cur = [m.group(1), []]
            cmds.append(cur)
        else:
            cur[1].append(float(m.group(2)))
    return cmds


def fmt(n):
    s = f"{n:.1f}"
    return s[:-2] if s.endswith(".0") else s


def transform(d, s, tx, ty):
    """Uniform scale s about (CX, CY), then translate to (tx, ty)."""
    out = []
    for cmd, p in parse(d):
        if cmd in "ML":
            pts = [(p[i], p[i + 1]) for i in range(0, len(p), 2)]
            t = " ".join(
                f"{fmt((x - CX) * s + tx)} {fmt((y - CY) * s + ty)}"
                for x, y in pts)
            out.append(f"{cmd}{t}")
        elif cmd == "C":
            pts = [(p[i], p[i + 1]) for i in range(0, len(p), 2)]
            t = " ".join(
                f"{fmt((x - CX) * s + tx)} {fmt((y - CY) * s + ty)}"
                for x, y in pts)
            # One C command per segment (bands have 1-2 segments).
            out.append(f"C{t}")
        elif cmd == "A":
            rx, ry, rot, large, sweep, x, y = p
            out.append(
                f"A{fmt(rx * s)} {fmt(ry * s)} {fmt(rot)} "
                f"{int(large)} {int(sweep)} "
                f"{fmt((x - CX) * s + tx)} {fmt((y - CY) * s + ty)}")
        elif cmd == "Z":
            out.append("Z")
        else:  # pragma: no cover
            raise ValueError(f"unsupported command {cmd}")
    return " ".join(out)


def grad_xml(stops, sx, sy, ex, ey, indent="            "):
    items = "\n".join(
        f'{indent}    <item android:offset="{o}" android:color="{c}"/>'
        for o, c in stops)
    return (
        f'{indent}<aapt:attr name="android:fillColor">\n'
        f'{indent}    <gradient\n'
        f'{indent}        android:type="linear"\n'
        f'{indent}        android:startX="{fmt(sx)}"\n'
        f'{indent}        android:startY="{fmt(sy)}"\n'
        f'{indent}        android:endX="{fmt(ex)}"\n'
        f'{indent}        android:endY="{fmt(ey)}">\n'
        f'{items}\n'
        f'{indent}    </gradient>\n'
        f'{indent}</aapt:attr>')


def band_xml(path_d, stops, mid_y, s, tx, ty):
    sx = (102 - CX) * s + tx
    ex = (410 - CX) * s + tx
    sy = ey = (mid_y - CY) * s + ty
    return (f'        <path android:pathData="{transform(path_d, s, tx, ty)}">\n'
            f'{grad_xml(stops, sx, sy, ex, ey)}\n'
            f'        </path>')


def write(path, text):
    full = os.path.join(ROOT, path)
    os.makedirs(os.path.dirname(full), exist_ok=True)
    with open(full, "w", encoding="utf-8") as f:
        f.write(text)
    print(f"wrote {path}")


BANNER_S = 165 / 290.7   # triangle height 165 of 180
ICON_S = 72 / 290.7      # triangle height 72 of 108 (safe zone)

# --- TV banner: 320x180, logo large, #0F0C29 ground -----------------------
bands = "\n".join(
    band_xml(d, stops, my, BANNER_S, 160, 90) for d, stops, my in BANDS)
banner = f"""<!-- v3.1.13 — Android TV launcher banner (16:9). Drawn from the
     real Aras IPTV logo (ribbon play triangle, Aras-IPTV-Logo.svg):
     the v3.1.12 banner used the old orange-TV mark, small and
     centred, and the launcher rasterised the small vector soft.
     The triangle now fills the tile; gradients are the logo's own. -->
<vector xmlns:android="http://schemas.android.com/apk/res/android"
    xmlns:aapt="http://schemas.android.com/aapt"
    android:width="320dp"
    android:height="180dp"
    android:viewportWidth="320"
    android:viewportHeight="180">
    <path
        android:fillColor="#0F0C29"
        android:pathData="M0,0h320v180H0z" />
    <group>
        <clip-path android:pathData="{transform(TRIANGLE, BANNER_S, 160, 90)}" />
{bands}
    </group>
</vector>
"""
write("android/app/src/main/res/drawable/tv_banner.xml", banner)

# --- Adaptive icon foreground: 108x108, triangle only ----------------------
bands_fg = "\n".join(
    band_xml(d, stops, my, ICON_S, 54, 54) for d, stops, my in BANDS)
foreground = f"""<!-- v3.1.13 — adaptive-icon foreground from the real logo
     (Aras-IPTV-Logo.svg). The legacy mipmap PNGs are still the
     Flutter default icon; on API 26+ this vector wins. -->
<vector xmlns:android="http://schemas.android.com/apk/res/android"
    xmlns:aapt="http://schemas.android.com/aapt"
    android:width="108dp"
    android:height="108dp"
    android:viewportWidth="108"
    android:viewportHeight="108">
    <group>
        <clip-path android:pathData="{transform(TRIANGLE, ICON_S, 54, 54)}" />
{bands_fg}
    </group>
</vector>
"""
write("android/app/src/main/res/drawable/ic_launcher_foreground.xml",
      foreground)

write("android/app/src/main/res/mipmap-anydpi-v26/ic_launcher.xml",
      """<?xml version="1.0" encoding="utf-8"?>
<!-- v3.1.13 — adaptive launcher icon: real logo on #0F0C29. -->
<adaptive-icon xmlns:android="http://schemas.android.com/apk/res/android">
    <background android:drawable="@color/ic_launcher_background" />
    <foreground android:drawable="@drawable/ic_launcher_foreground" />
</adaptive-icon>
""")

write("android/app/src/main/res/values/colors.xml",
      """<?xml version="1.0" encoding="utf-8"?>
<resources>
    <!-- v3.1.13 — adaptive-icon background: the logo's own ground. -->
    <color name="ic_launcher_background">#0F0C29</color>
</resources>
""")
print("done")
