# Memory: where it goes, and what keeps it small

Measured on this machine (Windows 11, 1440×900 at scale 2, the demo
library, a debug build rendering through `ui.Tester`, so the window's own
Direct3D surface is not counted):

| | before | after |
|---|---|---|
| working set, just opened | 154 MB | 92 MB |
| working set, after a full zoom sweep | 235 MB | 116 MB |
| glyph atlas | 4096² (16 + 64 MB) | 2048² (4 + 16 MB) |
| font files loaded | 98 MB | 35 MB |
| a frame at rest | 3.1 ms | 2.9 ms |
| a zoom frame, on average | 17–31 ms | 16–25 ms |
| a second zoom sweep | 19.4 ms/frame | 9.5 ms/frame |

The window itself adds its swap chain and Direct3D resources on top of
these numbers; the growth after touching the canvas was the atlas, and
that is what a window showed as "200 MB, then 300 MB".

## 1. Symbol glyphs made the text system load whole CJK fonts (98 → 35 MB)

nanoui loads an installed font file into memory the first time a *face* is
used, and keeps it for the life of the process. Only Segoe UI and the CJK
faces are really needed: 18 MB for 微软雅黑 (regular), 16 MB for its bold,
about 1 MB for Segoe UI and its semibold.

The extra 63 MB came from one glyph at a time. A character the UI font
lacks is looked for in a fixed fallback list, and every family on the way
that has not been loaded yet is read from disk *in full* to test it:

- `▦` (the date field's calendar) is not in 微软雅黑, so the search loaded
  微软雅黑 twice (two faces of one .ttc, 18 MB each) and then Noto Sans SC
  (16 MB) — 34 MB for one button.
- `▸`, `▾` and `✎` are not in any CJK face here, so the search loaded
  SimSun (17 MB) — which does not have them either — and then MS Gothic
  (8 MB): 25 MB for three arrows.

Now every symbol that CI/Segoe UI's coverage cannot promise is a drawn
icon (`ui.icon`: `chevron.right`, `chevron.down`, `checkmark`,
`magnifyingglass`, `doc`, `doc.text`, `rectangle.on.rectangle`) or a
character both faces have (`…`, `▼`, `日` for the calendar, `Enter`
instead of `↩`). Adding a symbol to a label? Check it against
`C:\Windows\Fonts\msyh.ttc` and `segoeui.ttf` first, or draw it.

## 2. Text no longer follows the wheel exactly (`src/canvas/layout.zig`: `textZoom`)

Card text used to be sized `base * zoom`. Every zoom notch therefore asked
for a new font size, and each size is rasterized once per glyph and packed
into the atlas — which never forgets. A single sweep left a few hundred
sizes behind.

`textZoom` snaps the zoom to a ladder of 12 steps per doubling (every step
is under 6%, the size of a wheel notch, so nothing visibly jumps). Cards,
connectors and layout still scale by the real zoom; only glyph sizes sit on
the ladder. A sweep now visits a few dozen sizes instead of one per frame,
which also cuts the frame time of a zoom in half.

## 3. The atlas is started over while zooming (`src/ui/text_atlas.zig`: `tick`)

nanoui's atlas only ever grows: 512² → 1024² → 2048² → 4096², and nothing
removes a size that is no longer on screen. While a zoom is in flight and
the page is more than three fifths full, this app clears it
(`atlas.reset()`): only rasterized glyphs go — shaped text and its places
stay valid — so the next frame draws the sizes in front of the gesture, and
the page never needs the 4096² step (80 MB of buffers, plus the texture on
the GPU). At rest nothing is dropped, so the window's own text keeps its
glyphs.

## Re-measuring

There is no counter to read from a person's Task Manager, so the numbers
above come from a throwaway `ui.Tester` harness: `GetProcessMemoryInfo`
for the working set, plus `c.text.db.loaded` (font bytes),
`c.text.atlas` (size, sprites, resets) and a `QueryPerformanceCounter`
around each `t.frame()`. A zoom sweep is ~27 frames in (`t.setMods(.{ .ctrl
= true })` and `t.scroll(720, 450, 24)`) and ~45 out. zflame could not
help here: it renders flamegraphs from perf/DTrace/Instruments/VTune
captures and has no Windows sampler.

## 4. Pictures are capped where they are drawn

- A file card draws the picture itself only for files under 1 MB, and only
  while the card is on screen; the bytes are read once and kept in a cache of
  at most 16 MB (`src/files/thumbs.zig`). A bigger picture keeps the shell icon, and
  the preview or the system's program shows it. The cache is cleared when
  `重新同步` may have changed a file.
- The preview panel refuses a file over 5 MB: too big to hold a copy of just to
  show a fraction, so the program that owns the file opens it instead
  (`previewFile` in `src/app/files.zig`). What the panel does read is freed when it closes,
  and is read on a worker (`src/files/preview_load.zig`) so the panel can paint its spinner
  while it waits.
