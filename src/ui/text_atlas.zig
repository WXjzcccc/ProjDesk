//! Keeping the glyph atlas from growing without end.
//!
//! Every text style a frame draws is rasterized once per font, size and
//! subpixel phase into one shared page, and nanoui's page only ever grows: it
//! starts at 512² and doubles up to 4096². Nothing removes a size that
//! scrolled off screen, so a canvas that is zoomed a lot ends up holding every
//! size the gesture passed through — at 4096² that is 16 MB of coverage plus
//! 64 MB of native colour, and a texture of the same size on the GPU.
//!
//! While a zoom is in flight the page is started over as soon as it is mostly
//! full: the sizes it held are behind the gesture, and the next frame draws
//! the sizes in front of it. Only rasterized glyphs go — shaped text, its
//! places and the fonts stay — so the cost is what a full page would have
//! charged anyway (it grows by copying the whole page), and the memory stays
//! a quarter of the ceiling. Nothing is dropped at rest: the UI's own text
//! keeps its glyphs for as long as it is on screen.
const ui = @import("nanoui").ui;
const app = @import("../app/state.zig");

/// The largest page this window keeps, in texels a side. 2048² is 4 MB of
/// coverage plus 16 MB of native colour.
pub const limit: u32 = 2048;

/// How full a page may get during a zoom before it starts over: three fifths
/// leaves room for the sizes the next frame adds.
const fill: u32 = 5;
const fill_full: u32 = 3;

/// A start-over costs a memset of the page; never twice within this many
/// seconds, so a short pinch cannot turn every frame into one.
const quiet: f64 = 0.2;

/// Once a frame, before anything is built: starts the page over if a zoom
/// left it mostly full (or bigger than `limit`).
pub fn tick(c: *ui.Context, s: *app.State) void {
    if (!s.zoom_touched) return;
    s.zoom_touched = false;
    if (c.time - s.atlas_reset_at < quiet) return;
    const atlas = &c.text.atlas;
    if (atlas.size <= limit and atlas.shelf_y * fill <= atlas.size * fill_full) return;
    atlas.reset();
    s.atlas_reset_at = c.time;
}
