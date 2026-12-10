/*
 * This file is part of mpv.
 *
 * mpv is free software; you can redistribute it and/or
 * modify it under the terms of the GNU Lesser General Public
 * License as published by the Free Software Foundation; either
 * version 2.1 of the License, or (at your option) any later version.
 *
 * mpv is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 * GNU Lesser General Public License for more details.
 *
 * You should have received a copy of the GNU Lesser General Public
 * License along with mpv.  If not, see <http://www.gnu.org/licenses/>.
 *
 * Modified by XMPlayer (Xerge-xmp), 2026.
 */

#include <dlfcn.h>
#include <inttypes.h>

#include <libavcodec/jni.h>
#include <android/native_window_jni.h>

#include "android_common.h"
#include "common/msg.h"
#include "misc/jni.h"
#include "options/m_config.h"
#include "vo.h"

struct vo_android_state {
    struct mp_log *log;
    ANativeWindow *native_window;
    int64_t bound_wid;   // the WinID the current native_window was created from (for live-swap detection)
    double display_fps_seen;   // last `android-display-fps` reported up (change detection)
    double content_fps;        // last VOCTRL_CONTENT_FPS (re-applied to every newly bound window)
    struct mp_vo_opts *opts;   // the VO's options (android-frame-rate-hint gates every hint)
    bool hint_seen;            // last `android-frame-rate-hint` acted on (change detection)
};

// REFRESH-RATE MATCHING (owner 2026-10-03). ANativeWindow_setFrameRate is the NDK twin of the
// Surface.setFrameRate call ExoPlayer makes for every video (media3 VideoFrameReleaseHelper.Api30):
// the content's rate with FRAME_RATE_COMPATIBILITY_FIXED_SOURCE, or 0 with DEFAULT to clear. The
// two-argument form changes the display mode only where that is SEAMLESS — the same default ExoPlayer
// runs. API 30+, and this library supports older devices, so it is resolved at run time.
typedef int32_t (*set_frame_rate_fn)(ANativeWindow *window, float frame_rate, int8_t compatibility);
#define XMP_FRAME_RATE_COMPATIBILITY_DEFAULT      0
#define XMP_FRAME_RATE_COMPATIBILITY_FIXED_SOURCE 1

static set_frame_rate_fn resolve_set_frame_rate(void)
{
    static set_frame_rate_fn fn;
    static bool resolved;
    if (!resolved) {
        void *lib = dlopen("libandroid.so", RTLD_NOW);
        if (lib)
            fn = (set_frame_rate_fn)dlsym(lib, "ANativeWindow_setFrameRate");
        resolved = true;
    }
    return fn;
}

static void apply_frame_rate(struct vo_android_state *ctx, ANativeWindow *window, double fps)
{
    if (!window)
        return;
    // "Match frame rate: Off" (android-frame-rate-hint=no): never ask for the content's rate — clear instead,
    // so a hint set before the switch is withdrawn too.
    if (fps > 0 && ctx->opts && !ctx->opts->android_frame_rate_hint)
        fps = 0;
    set_frame_rate_fn fn = resolve_set_frame_rate();
    if (!fn) {
        MP_VERBOSE(ctx, "frame-rate hint %.3f skipped: ANativeWindow_setFrameRate unavailable (API < 30)\n", fps);
        return;
    }
    int8_t compat = fps > 0 ? XMP_FRAME_RATE_COMPATIBILITY_FIXED_SOURCE
                            : XMP_FRAME_RATE_COMPATIBILITY_DEFAULT;
    int32_t r = fn(window, fps > 0 ? (float)fps : 0.0f, compat);
    MP_INFO(ctx, "frame-rate hint -> %.3f fps (%s) rc=%d\n", fps,
            fps > 0 ? "fixed-source" : "cleared", (int)r);
}

double vo_android_display_fps(struct vo *vo)
{
    return vo->opts->android_display_fps;
}

bool vo_android_display_fps_changed(struct vo *vo)
{
    struct vo_android_state *ctx = vo->android;
    if (!ctx)
        return false;
    double fps = vo->opts->android_display_fps;
    if (fps == ctx->display_fps_seen)
        return false;
    MP_INFO(ctx, "display refresh rate %.3f -> %.3f Hz\n", ctx->display_fps_seen, fps);
    ctx->display_fps_seen = fps;
    return true;
}

bool vo_android_frame_rate_hint_changed(struct vo *vo)
{
    struct vo_android_state *ctx = vo->android;
    if (!ctx)
        return false;
    bool on = vo->opts->android_frame_rate_hint;
    if (on == ctx->hint_seen)
        return false;
    MP_INFO(ctx, "frame-rate hint %s\n", on ? "on" : "off");
    ctx->hint_seen = on;
    apply_frame_rate(ctx, ctx->native_window, ctx->content_fps);   // re-apply (or clear) on the live window
    return true;
}

void vo_android_set_content_fps(struct vo *vo, double fps)
{
    struct vo_android_state *ctx = vo->android;
    if (!ctx)
        return;
    ctx->content_fps = fps;
    apply_frame_rate(ctx, ctx->native_window, fps);
}

bool vo_android_init(struct vo *vo)
{
    vo->android = talloc_zero(vo, struct vo_android_state);
    struct vo_android_state *ctx = vo->android;

    *ctx = (struct vo_android_state){
        .log = mp_log_new(ctx, vo->log, "android"),
        // Baseline = the rate the client set before this VO existed (vo.c reads it at VO start), so a
        // later change is measured against what mpv actually assumed — not against "unknown".
        .display_fps_seen = vo->opts->android_display_fps,
        .opts = vo->opts,
        .hint_seen = vo->opts->android_frame_rate_hint,
    };

    JNIEnv *env = MP_JNI_GET_ENV(ctx);
    if (!env) {
        MP_FATAL(ctx, "Could not attach java VM.\n");
        goto fail;
    }

    // SURFACELESS INIT (LAUNCHER_RESIDENT_MPV_WARMING_SPEC §3). A whitelisted launcher warms the mpv
    // engine at BOOT, before any video surface exists — so a missing WinID at init is NORMAL, not
    // fatal. Start with no window; the first vo_android_swap_surface (driven by the client setting
    // `wid` once a card/fullscreen appears, via VOCTRL_VO_OPTS_CHANGED) creates the window live. This
    // is the same swap path that already handles null->real, so no new machinery — init just tolerates
    // starting null instead of FATAL-ing.
    // WHICH SURFACE TO INIT AGAINST. A VO reinit (triggered by the UPDATE_VO `wid`) runs on the VO
    // thread and can fire LONG after the first bind, by which time `wid` points at the FIRST card's
    // Surface — which has since been destroyed (its card scrolled away). Using it here means
    // ANativeWindow_fromSurface returns null → FATAL → mpv deselects the video track → black card
    // with audio (measured: "Failed to create ANativeWindow" → "Video: no video"). The LIVE surface
    // is `android-surface`, which the client updates on every swap. Prefer it; fall back to WinID
    // only when no swap has happened yet. This makes a reinit bind the CURRENT window, not a corpse.
    int64_t win = vo->opts->android_surface;
    if (win == 0 || win == -1)
        win = vo->opts->WinID;      // no live swap yet → the first-bind wid
    if (win == 0 || win == -1) {
        ctx->native_window = NULL;
        ctx->bound_wid = win;       // remember "no surface" so the first swap detects the change
        MP_INFO(ctx, "surfaceless init (no live surface yet) — window deferred to first swap\n");
        return true;
    }
    jobject surface = (jobject)(intptr_t)win;
    ctx->native_window = ANativeWindow_fromSurface(env, surface);
    if (!ctx->native_window) {
        // The chosen surface was destroyed before this reinit ran (fast card churn). Do NOT FATAL —
        // that kills the whole VO and makes mpv drop the video track. Defer to the next live swap,
        // which rebinds when a valid surface arrives (VOCTRL_VO_OPTS_CHANGED → vo_android_swap_surface).
        ctx->native_window = NULL;
        ctx->bound_wid = win;
        MP_WARN(ctx, "surface for init is gone (card churned before VO reinit) — deferring to next swap\n");
        return true;
    }
    ctx->bound_wid = win;
    if (ctx->content_fps > 0)
        apply_frame_rate(ctx, ctx->native_window, ctx->content_fps);

    return true;
fail:
    talloc_free(ctx);
    vo->android = NULL;
    return false;
}

void vo_android_uninit(struct vo *vo)
{
    struct vo_android_state *ctx = vo->android;
    if (!ctx)
        return;

    if (ctx->native_window)
        ANativeWindow_release(ctx->native_window);

    talloc_free(ctx);
    vo->android = NULL;
}

ANativeWindow *vo_android_native_window(struct vo *vo)
{
    struct vo_android_state *ctx = vo->android;
    return ctx->native_window;
}

// IPTV-first live surface swap. Rebind native_window to the CURRENT `android-surface` (NOT `wid`).
// `wid` is UPDATE_VO and triggers a full reinit_video_chain; `android-surface` has no update flag, so a
// change fires only VOCTRL_VO_OPTS_CHANGED and we rebind the surface WITHOUT tearing the decoder/VO
// down. Returns true only when a real rebind happened (caller rebuilds EGL surface state).
bool vo_android_swap_surface(struct vo *vo)
{
    struct vo_android_state *ctx = vo->android;
    if (!ctx)
        return false;

    // The swap handle. 0 = "no swap requested" (the default / first-init case where wid was used).
    int64_t new_wid = vo->opts->android_surface;
    if (new_wid == 0)
        return false;   // no live swap requested — plain opts change, no-op
    if (new_wid == ctx->bound_wid)
        return false;   // same surface already bound — no-op

    // A negative sentinel (-1) means "surface gone" (detach). Release and clear.
    if (new_wid == -1) {
        if (ctx->native_window) {
            if (ctx->content_fps > 0)
                apply_frame_rate(ctx, ctx->native_window, 0);
            ANativeWindow_release(ctx->native_window);
            ctx->native_window = NULL;
        }
        ctx->bound_wid = new_wid;
        MP_INFO(ctx, "surface detached (wid=%"PRId64")\n", new_wid);
        return true;
    }

    JNIEnv *env = MP_JNI_GET_ENV(ctx);
    if (!env) {
        MP_ERR(ctx, "swap: could not attach java VM\n");
        return false;
    }
    ANativeWindow *old = ctx->native_window;
    jobject surface = (jobject)(intptr_t)new_wid;
    ANativeWindow *nw = ANativeWindow_fromSurface(env, surface);
    if (!nw) {
        MP_ERR(ctx, "swap: ANativeWindow_fromSurface failed for wid=%"PRId64"\n", new_wid);
        return false;   // keep the old window rather than going to a null surface
    }
    ctx->native_window = nw;
    ctx->bound_wid = new_wid;
    if (ctx->content_fps > 0) {
        apply_frame_rate(ctx, nw, ctx->content_fps);
        if (old)
            apply_frame_rate(ctx, old, 0);
    }
    if (old)
        ANativeWindow_release(old);
    MP_INFO(ctx, "surface swapped live -> wid=%"PRId64" (%dx%d)\n", new_wid,
            ANativeWindow_getWidth(nw), ANativeWindow_getHeight(nw));
    return true;
}

bool vo_android_surface_size(struct vo *vo, int *out_w, int *out_h)
{
    struct vo_android_state *ctx = vo->android;

    int w = vo->opts->android_surface_size.w,
        h = vo->opts->android_surface_size.h;
    if (!w)
        w = ANativeWindow_getWidth(ctx->native_window);
    if (!h)
        h = ANativeWindow_getHeight(ctx->native_window);

    if (w <= 0 || h <= 0) {
        MP_ERR(ctx, "Failed to get height and width.\n");
        return false;
    }
    *out_w = w;
    *out_h = h;
    return true;
}
