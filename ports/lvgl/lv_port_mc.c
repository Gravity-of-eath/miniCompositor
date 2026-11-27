/*
 * LVGL 8.1 port for mc surfaces.
 *
 * Render mode: FULL with two buffers pointing straight at the mc surface's
 * two shm halves. LVGL repaints the whole screen into the active buffer each
 * frame, so every buffer we commit is fully painted (no stale/transparent
 * scanlines). We tried DIRECT (only redraw invalid areas, rely on LVGL's
 * cross-buffer dirty tracking) but our commit/rotate left never-painted
 * alpha=0 scanlines in one buffer that showed as transparent "white lines"
 * over an opaque base. FULL is still zero-copy (render straight into the mc
 * buffer); the only cost is a full redraw per frame, fine at 800x480.
 *
 * Surfaces with role=POPUP can have a transparent screen: simply call
 *   lv_obj_set_style_bg_opa(lv_scr_act(), LV_OPA_TRANSP, 0);
 * before building the UI. LVGL 8 honors that at render time when
 * LV_COLOR_SCREEN_TRANSP is enabled and writes
 * alpha=0 where no widget is drawn, so the compositor sees real transparency
 * outside rounded corners.
 *
 * Tick: lv_conf.h uses LV_TICK_CUSTOM_SYS_TIME_EXPR(custom_tick_get()).
 *
 * LVGL 8 caveat: lv_disp_flush_ready() clears draw_buf->buf_act when
 * screen_transp=1. That is correct for copy-based display drivers, but here
 * buf_act is a zero-copy mc buffer already committed to the compositor. We
 * therefore clear the next buffer only after the compositor releases it, and
 * call flush_ready with screen_transp temporarily disabled.
 */
#define _GNU_SOURCE
#include "lv_port_mc.h"

#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#define MAX_FRAME_DMG 8
#define MAX_HOLES     4

typedef struct { int16_t x, y, w, h; } hole_rect_t;
static hole_rect_t g_holes[MAX_HOLES];
static int         g_n_holes;

static mc_surface_t  *g_surf;
static int            g_w, g_h, g_stride;
static lv_disp_t     *g_disp;
static lv_disp_draw_buf_t g_draw_buf;
static lv_disp_drv_t g_disp_drv;

/* 内部状态跟踪（从 lifecycle 事件更新）*/
static volatile int g_is_hidden = 0;

/* Per-frame damage list. Each flush_cb invocation appends one rect; on
 * lv_disp_flush_is_last() we commit with the accumulated list. */
static mc_rect_t      g_dmg[MAX_FRAME_DMG];
static int            g_dmg_n;

/* Which mc buffer LVGL is currently rendering into (0 or 1). LVGL gives
 * us px_map = the start of the active draw buffer, which matches one of
 * the mc buffer map pointers; we figure out which by pointer comparison. */
static uint8_t *g_buf_addr[2];
static int      g_force_opaque;

static uint32_t mc_tick_cb(void)
{
    static struct timespec t0;
    static int inited;
    if (!inited) { clock_gettime(CLOCK_MONOTONIC, &t0); inited = 1; }
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    int64_t total_ns = (int64_t)(t.tv_sec - t0.tv_sec) * 1000000000LL
                     + (int64_t)(t.tv_nsec - t0.tv_nsec);
    return (uint32_t)(total_ns / 1000000);
}

uint32_t custom_tick_get(void)
{
    return mc_tick_cb();
}

static void dmg_append(int x, int y, int w, int h)
{
    if (g_dmg_n < MAX_FRAME_DMG) {
        g_dmg[g_dmg_n++] = (mc_rect_t){
            (int16_t)x, (int16_t)y, (int16_t)w, (int16_t)h
        };
        return;
    }
    /* Overflow: bbox-merge into slot 0. */
    int x0 = g_dmg[0].x < x ? g_dmg[0].x : x;
    int y0 = g_dmg[0].y < y ? g_dmg[0].y : y;
    int x1a = g_dmg[0].x + g_dmg[0].w;
    int x1b = x + w;
    int y1a = g_dmg[0].y + g_dmg[0].h;
    int y1b = y + h;
    int x1 = x1a > x1b ? x1a : x1b;
    int y1 = y1a > y1b ? y1a : y1b;
    g_dmg[0].x = (int16_t)x0; g_dmg[0].y = (int16_t)y0;
    g_dmg[0].w = (int16_t)(x1 - x0); g_dmg[0].h = (int16_t)(y1 - y0);
}

/* Force alpha=0 across a hole rect within the given buffer. Also clears
 * RGB to 0 (a precaution: even if the compositor only honored alpha, we
 * don't want stale-looking pixels showing through gradient-y blends). */
static void punch_hole_in_buf(uint8_t *buf, const hole_rect_t *r)
{
    int x0 = r->x, y0 = r->y, x1 = r->x + r->w, y1 = r->y + r->h;
    if (x0 < 0) x0 = 0;
    if (y0 < 0) y0 = 0;
    if (x1 > g_w) x1 = g_w;
    if (y1 > g_h) y1 = g_h;
    if (x0 >= x1 || y0 >= y1) return;
    int line_bytes = (x1 - x0) * 4;
    for (int y = y0; y < y1; y++) {
        memset(buf + (size_t)y * g_stride + (size_t)x0 * 4, 0, line_bytes);
    }
}

static void force_opaque_alpha(uint8_t *buf)
{
    if (!buf) return;
    for (int y = 0; y < g_h; y++) {
        uint8_t *p = buf + (size_t)y * g_stride + 3;
        for (int x = 0; x < g_w; x++, p += 4) {
            *p = 255;
        }
    }
}

static void lvgl8_prepare_next_draw_buffer(int committed_idx)
{
    int next_idx = 1 - committed_idx;
    if (next_idx < 0 || next_idx >= 2 || !g_buf_addr[next_idx]) return;

    int r = mc_surface_wait_buf_free(g_surf, next_idx);
    if (r == 0) {
        memset(g_buf_addr[next_idx], 0, (size_t)g_stride * (size_t)g_h);
    }
}

static void lvgl8_flush_ready_without_autoclear(lv_disp_drv_t *drv)
{
    uint32_t screen_transp = drv->screen_transp;
    drv->screen_transp = 0;
    lv_disp_flush_ready(drv);
    drv->screen_transp = screen_transp;
}

static void mc_flush_cb(lv_disp_drv_t *drv,
                        const lv_area_t *area,
                        lv_color_t *color_p)
{
    uint8_t *px_map = (uint8_t *)color_p;

    /* `px_map` is the start of the active draw buffer (i.e. one of our
     * mc shm pointers). It identifies which mc buffer LVGL rendered into
     * this frame; we map it back to an index by pointer comparison below. */
    int aw = area->x2 - area->x1 + 1;
    int ah = area->y2 - area->y1 + 1;
    dmg_append(area->x1, area->y1, aw, ah);

    if (lv_disp_flush_is_last(drv)) {
        int idx = (px_map == g_buf_addr[0]) ? 0
                : (px_map == g_buf_addr[1]) ? 1 : -1;
        if (idx >= 0) {
            if (g_force_opaque) {
                force_opaque_alpha(g_buf_addr[idx]);
            }
            /* Punch any registered holes in the buffer LVGL just produced
             * and add them to the damage list so the compositor refreshes
             * those screen regions even if nothing else changed. */
            for (int i = 0; i < g_n_holes; i++) {
                punch_hole_in_buf(g_buf_addr[idx], &g_holes[i]);
                dmg_append(g_holes[i].x, g_holes[i].y,
                           g_holes[i].w, g_holes[i].h);
            }
            int ret = mc_surface_commit_idx(g_surf, idx, g_dmg, g_dmg_n);
            if (ret == 0) {
                lvgl8_prepare_next_draw_buffer(idx);
            }
        }
        g_dmg_n = 0;
    }
    lvgl8_flush_ready_without_autoclear(drv);
}

void lv_port_mc_add_hole(int x, int y, int w, int h)
{
    if (g_n_holes >= MAX_HOLES) return;
    g_holes[g_n_holes++] = (hole_rect_t){
        (int16_t)x, (int16_t)y, (int16_t)w, (int16_t)h
    };
}

void lv_port_mc_clear_holes(void) { g_n_holes = 0; }

void lv_port_mc_set_force_opaque(int enabled)
{
    g_force_opaque = enabled ? 1 : 0;
}

/* ===== Input ===== */

static mc_ctx_t       *g_indev_ctx;
static int16_t         g_in_x, g_in_y;
static lv_indev_state_t g_in_state = LV_INDEV_STATE_RELEASED;
static lv_indev_drv_t  g_indev_drv;

static lv_port_mc_event_cb_t g_user_event_cb;
static void                 *g_user_event_user;

void lv_port_mc_set_event_cb(lv_port_mc_event_cb_t cb, void *user)
{
    g_user_event_cb   = cb;
    g_user_event_user = user;
}

static void mc_indev_read_cb(lv_indev_drv_t *indev_drv, lv_indev_data_t *data)
{
    (void)indev_drv;
    /* Drain everything mc has queued; keep the latest snapshot. */
    mc_event_t ev;
    while (mc_dispatch(g_indev_ctx, &ev, 0) > 0) {
        if (ev.kind == MC_EV_TOUCH) {
            g_in_x = ev.touch.x;
            g_in_y = ev.touch.y;
            switch (ev.touch.state) {
            case MC_TOUCH_STATE_DOWN:
            case MC_TOUCH_STATE_MOVE:
                g_in_state = LV_INDEV_STATE_PRESSED;
                break;
            case MC_TOUCH_STATE_UP:
            default:
                g_in_state = LV_INDEV_STATE_RELEASED;
                break;
            }
        } else if (ev.kind == MC_EV_LIFECYCLE) {
            /* Update hidden state from lifecycle events.
             * state 2 = OCCLUDED, state 5 = BY_USER */
            if (ev.lc.state == 2 || ev.lc.state == 5) {
                g_is_hidden = 1;
            } else if (ev.lc.state == 1) {  /* VISIBLE */
                g_is_hidden = 0;
            }
        } else if (g_user_event_cb) {
            /* Hand non-touch events (bus etc.) to the user. NB: ev.bus.*
             * pointers borrow into the ctx rx buf and become invalid on
             * the next dispatch -- so the callback must process them
             * synchronously (e.g. copy or update UI immediately). */
            g_user_event_cb(&ev, g_user_event_user);
        }
    }
    data->point.x = g_in_x;
    data->point.y = g_in_y;
    data->state   = g_in_state;
}

int lv_port_mc_input_init(mc_ctx_t *ctx)
{
    if (!ctx) return -1;
    if (!g_disp) return -1;
    g_indev_ctx = ctx;
    g_in_state  = LV_INDEV_STATE_RELEASED;
    g_in_x = g_in_y = 0;

    lv_indev_drv_init(&g_indev_drv);
    g_indev_drv.type    = LV_INDEV_TYPE_POINTER;
    g_indev_drv.read_cb = mc_indev_read_cb;
    g_indev_drv.disp    = g_disp;
    lv_indev_t *indev = lv_indev_drv_register(&g_indev_drv);
    if (!indev) return -1;
    return 0;
}

int lv_port_mc_init(mc_surface_t *surf, int w, int h, int draw_buf_lines)
{
    (void)draw_buf_lines;

    if (!surf || w <= 0 || h <= 0) return -1;
    if (mc_surface_n_buf(surf) != 2) return -1;

    g_surf = surf;
    g_w = w; g_h = h;
    g_dmg_n = 0;

    int s;
    g_buf_addr[0] = (uint8_t *)mc_surface_buf_at(surf, 0, &s);
    g_buf_addr[1] = (uint8_t *)mc_surface_buf_at(surf, 1, NULL);
    if (!g_buf_addr[0] || !g_buf_addr[1]) return -1;
    g_stride = s;
    if (s != w * 4) {
        /* DIRECT mode assumes stride = w * bpp. Surface is allocated that
         * way by the compositor; abort if anything was unexpectedly padded. */
        return -1;
    }

    /* Zero both buffers up front so any pixels LVGL never touches (e.g.
     * outside a popup's rounded card) start out alpha=0. */
    size_t bytes = (size_t)g_stride * h;
    memset(g_buf_addr[0], 0, bytes);
    memset(g_buf_addr[1], 0, bytes);

    lv_disp_draw_buf_init(&g_draw_buf,
                          g_buf_addr[0], g_buf_addr[1],
                          (uint32_t)(w * h));

    lv_disp_drv_init(&g_disp_drv);
    g_disp_drv.draw_buf = &g_draw_buf;
    g_disp_drv.flush_cb = mc_flush_cb;
    g_disp_drv.hor_res  = w;
    g_disp_drv.ver_res  = h;
    g_disp_drv.full_refresh = 1;
    g_disp_drv.screen_transp = 1;

    g_disp = lv_disp_drv_register(&g_disp_drv);
    if (!g_disp) return -1;
    return 0;
}

void lv_port_mc_deinit(void)
{
    if (g_disp) {
        lv_disp_remove(g_disp);   /* also frees its default screen */
        g_disp = NULL;
    }
    g_surf = NULL;
    g_indev_ctx = NULL;
    g_buf_addr[0] = g_buf_addr[1] = NULL;
    g_dmg_n = 0;
    g_n_holes = 0;
    g_force_opaque = 0;
}

/* ===== Surface Visibility Control ===== */

void lv_port_mc_show(void)
{
    if (g_surf) {
        mc_surface_show(g_surf);
    }
}

void lv_port_mc_hide(void)
{
    if (g_surf) {
        mc_surface_hide(g_surf);
    }
}

int lv_port_mc_is_visible(void)
{
    return !g_is_hidden;
}

void lv_port_mc_set_input_enabled(int enabled)
{
    if (g_surf) {
        mc_surface_set_input_enabled(g_surf, enabled);
    }
}

int lv_port_mc_is_input_enabled(void)
{
    if (g_surf) {
        return mc_surface_is_input_enabled(g_surf);
    }
    return 0;
}
