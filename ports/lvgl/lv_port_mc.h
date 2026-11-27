#ifndef LV_PORT_MC_H
#define LV_PORT_MC_H

#include "mc.h"
#include "lvgl.h"

/* Bind an LVGL display to a mc surface. Returns 0 on success.
 *
 * Uses LVGL 8 full_refresh with the surface's two shm buffers as the LVGL
 * draw buffers. LVGL repaints the whole screen into the active buffer before
 * each commit, so we don't have to copy anything ourselves.
 *
 * `draw_buf_lines` is unused (kept for API stability with the old port).
 */
int lv_port_mc_init(mc_surface_t *surf, int w, int h, int draw_buf_lines);

/* Register an LVGL pointer input device that pulls events from mc_dispatch.
 * The mc context must be the one that owns `surf` from lv_port_mc_init. */
int lv_port_mc_input_init(mc_ctx_t *ctx);

/* Optional: install a callback invoked for any non-touch mc_event_t that
 * the input driver drains from mc_dispatch (e.g. BUS messages). Without
 * this, those events would be silently dropped because the indev read_cb
 * owns the dispatch loop. */
typedef void (*lv_port_mc_event_cb_t)(const mc_event_t *ev, void *user);
void lv_port_mc_set_event_cb(lv_port_mc_event_cb_t cb, void *user);

/* Register a rectangular "hole" in surface coords. After LVGL finishes
 * rendering each frame, the port forces alpha=0 across all registered
 * holes before committing to the compositor. Useful to punch a true
 * see-through window through e.g. a POPUP card, even though LVGL itself
 * has no "clear to transparent" blend mode.
 *
 * Holes are persistent across frames; call lv_port_mc_clear_holes() to
 * reset. Up to 4 holes supported. */
void lv_port_mc_add_hole(int x, int y, int w, int h);
void lv_port_mc_clear_holes(void);

/* Optional: force every rendered pixel's alpha to 255 before commit.
 * Use this for fullscreen LVGL clients that must fully cover lower YUV/video
 * layers. Leave disabled for popup/OSD clients that need real transparency. */
void lv_port_mc_set_force_opaque(int enabled);

/* Tear down the display created by lv_port_mc_init so the port can be
 * re-init'd against a different surface (e.g. a toast shown repeatedly).
 * Deletes the LVGL display (and its screen objects) and drops the surface
 * reference. Safe to call when not initialized. */
void lv_port_mc_deinit(void);

/* 显示/隐藏控制（新增）*/
void lv_port_mc_show(void);
void lv_port_mc_hide(void);
int  lv_port_mc_is_visible(void);

/* 输入事件控制（新增）*/
void lv_port_mc_set_input_enabled(int enabled);
int  lv_port_mc_is_input_enabled(void);

#endif
