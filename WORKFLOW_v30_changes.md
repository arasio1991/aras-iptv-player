# v3.0 workflow changes — apply in the GitHub web UI

The v3.0 code is pushed WITHOUT touching `.github/workflows`
(GitHub Apps get 403 on workflow files). The user applies these
two changes to `.github/workflows/build-apk.yml` in the web UI,
then the next push builds v3.0 with the new icon + OMDb key.

## Change 1 — launcher icon from the new logo SVG

The repo now carries the new logo as TEXT: `assets/logo.svg`
(the ribbon play-triangle, dark navy bg — approved by the user
2026-10-27 ~22:00). CI renders it into the 5 mipmap PNGs,
replacing the old Python-drawn sky-blue icon.

In the **"Prepare binary assets (icons, wrapper jar, font)"** step,
REPLACE the whole Python icon-generator block (the `def png...`
/ `def icon...` / `for d, s in [...]` part) with:

```yaml
      - name: Prepare binary assets (icons, wrapper jar, font)
        run: |
          sudo apt-get update -qq && sudo apt-get install -y -qq libcairo2 > /dev/null
          pip install --quiet cairosvg
          python3 - <<'PY'
          import cairosvg, os
          for d, s in [("mdpi",48),("hdpi",72),("xhdpi",96),("xxhdpi",144),("xxxhdpi",192)]:
              p = f"android/app/src/main/res/mipmap-{d}/ic_launcher.png"
              os.makedirs(os.path.dirname(p), exist_ok=True)
              cairosvg.svg2png(url="assets/logo.svg", write_to=p,
                               output_width=s, output_height=s)
              print("wrote", p)
          PY
          curl -sL --max-time 60 -o android/gradle/wrapper/gradle-wrapper.jar "https://raw.githubusercontent.com/gradle/gradle/v9.3.1/gradle/wrapper/gradle-wrapper.jar"
          curl -sL --max-time 60 -o fonts/Cairo.ttf "https://github.com/google/fonts/raw/main/ofl/cairo/Cairo%5Bslnt%2Cwght%5D.ttf"
          ls -l android/gradle/wrapper/gradle-wrapper.jar fonts/Cairo.ttf android/app/src/main/res/mipmap-xxxhdpi/ic_launcher.png
```

Notes:
- The `curl` lines for gradle-wrapper.jar and Cairo.ttf stay EXACTLY
  as they are — only the icon-generation Python is replaced.
- The SVG is 512x512 with the logo filling the canvas; rendering it
  at each mipmap size gives a full-bleed icon (no padding added).
- No adaptive-icon XML exists in the app (manifest uses
  `@mipmap/ic_launcher` only), so the 5 PNGs are the whole icon.

## Change 2 — OMDb API key via GitHub secret (never in source)

The user confirmed 2026-10-27 ~22:06 that the OMDb key MUST be in
the build. The key is read at build time from
`--dart-define=OMDB_API_KEY=...` (see `lib/ratings.dart` —
`omdbApiKeyDefine`). The key itself lives ONLY in a GitHub secret.

1. In the repo: **Settings → Secrets and variables → Actions →
   New repository secret** — name: `OMDB_API_KEY`, value: the key
   (free plan, 1,000 requests/day — obtained 2026-10-27 ~22:11 and
   verified working live). DONE 2026-10-27 ~22:13 ("Repository
   secret added"). The value must NEVER be written into any source
   file, doc, or commit — it lives only in the secret. Caveat: the
   key was signed up with a temporary email, so it cannot be
   recovered if lost; it can later be replaced with a key signed up
   on the user's own email (just update the secret, no code change).
2. In the workflow, in the **"Build release APK (arm64)"** step,
   change the build line to:

```yaml
      - name: Build release APK (arm64)
        run: flutter build apk --release --target-platform android-arm64 --dart-define=OMDB_API_KEY=${{ secrets.OMDB_API_KEY }}
```

Notes:
- The key is baked into the APK at build time (normal for an OMDb
  free key) but NEVER appears in the repo source, git history, or
  logs.
- The app ALSO accepts a key typed in Settings → "مفتاح OMDb"
  (secure storage); the Settings key wins when both are set, so
  the key can be added/changed on-device without a rebuild.

## Order of operations

1. Push the v3.0 code (manifest: `~/workspace/aras-iptv-player-v30-manifest.txt`).
2. Apply Change 1 + Change 2 above in the web UI (one commit on
   `.github/workflows/build-apk.yml` — editing the file in the web
   UI triggers a build of the pushed code).
3. The release that comes out of that run is v3.0 (3.0.0+13).
   Ignore any v1.2.21-style redundant build from a docs-only push.
