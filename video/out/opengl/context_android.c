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

#include <EGL/egl.h>
#include <EGL/eglext.h>

#include "video/out/android_common.h"
#include "egl_helpers.h"
#include "common/common.h"
#include "context.h"

struct priv {
    struct GL gl;
    EGLDisplay egl_display;
    EGLContext egl_context;
    EGLSurface egl_surface;
    EGLConfig  egl_config;      // kept from init so a live surface swap reuses the SAME config/context
    bool       egl_pbuffer_warm; // true while egl_surface is the 1x1 warm pbuffer (no window yet)
};

static void android_swap_buffers(struct ra_ctx *ctx)
{
    struct priv *p = ctx->priv;
    eglSwapBuffers(p->egl_display, p->egl_surface);
}

static void android_uninit(struct ra_ctx *ctx)
{
    struct priv *p = ctx->priv;
    ra_gl_ctx_uninit(ctx);

    if (p->egl_surface) {
        eglMakeCurrent(p->egl_display, EGL_NO_SURFACE, EGL_NO_SURFACE,
                       EGL_NO_CONTEXT);
        eglDestroySurface(p->egl_display, p->egl_surface);
    }
    if (p->egl_context)
        eglDestroyContext(p->egl_display, p->egl_context);

    vo_android_uninit(ctx->vo);
}

static bool android_init(struct ra_ctx *ctx)
{
    struct priv *p = ctx->priv = talloc_zero(ctx, struct priv);

    if (!vo_android_init(ctx->vo))
        goto fail;

    p->egl_display = eglGetDisplay(EGL_DEFAULT_DISPLAY);
    if (!eglInitialize(p->egl_display, NULL, NULL)) {
        MP_FATAL(ctx, "EGL failed to initialize.\n");
        goto fail;
    }

    EGLConfig config;
    if (!mpegl_create_context(ctx, p->egl_display, &p->egl_context, &config))
        goto fail;
    p->egl_config = config;   // remember for live surface swaps (reuse config + context, new surface)

    ANativeWindow *native_window = vo_android_native_window(ctx->vo);
    EGLint format;
    eglGetConfigAttrib(p->egl_display, config, EGL_NATIVE_VISUAL_ID, &format);

    if (native_window) {
        // Normal path: a real window at init.
        ANativeWindow_setBuffersGeometry(native_window, 0, 0, format);
        p->egl_surface = eglCreateWindowSurface(p->egl_display, config,
                                        (EGLNativeWindowType)native_window, NULL);
        if (p->egl_surface == EGL_NO_SURFACE) {
            MP_FATAL(ctx, "Could not create EGL surface!\n");
            goto fail;
        }
    } else {
        // SURFACELESS WARM (LAUNCHER_RESIDENT_MPV_WARMING_SPEC §3). No window yet — init the GL/RA
        // context against a 1x1 PBUFFER so eglMakeCurrent + ra_gl_ctx_init succeed and the engine is
        // fully warm. The first real surface replaces this pbuffer with a window surface via the live
        // swap (android_rebind_egl_surface). A pbuffer is used (not a surfaceless-context extension)
        // because it works on every GLES driver without relying on EGL_KHR_surfaceless_context.
        p->egl_pbuffer_warm = true;
        const EGLint pb[] = { EGL_WIDTH, 1, EGL_HEIGHT, 1, EGL_NONE };
        p->egl_surface = eglCreatePbufferSurface(p->egl_display, config, pb);
        if (p->egl_surface == EGL_NO_SURFACE) {
            MP_FATAL(ctx, "Could not create warm pbuffer surface!\n");
            goto fail;
        }
        MP_INFO(ctx, "surfaceless warm: GL context on 1x1 pbuffer; window deferred to first swap\n");
    }

    if (!eglMakeCurrent(p->egl_display, p->egl_surface, p->egl_surface,
                        p->egl_context)) {
        MP_FATAL(ctx, "Failed to set context!\n");
        goto fail;
    }

    mpegl_load_functions(&p->gl, ctx->log);

    struct ra_ctx_params params = {
        .swap_buffers = android_swap_buffers,
    };

    if (!ra_gl_ctx_init(ctx, &p->gl, params))
        goto fail;

    return true;
fail:
    android_uninit(ctx);
    return false;
}

static bool android_reconfig(struct ra_ctx *ctx)
{
    int w, h;
    if (!vo_android_surface_size(ctx->vo, &w, &h))
        return false;

    // Update window geometry to prevent screen tearing
    ANativeWindow *native_window = vo_android_native_window(ctx->vo);
    if (native_window) {
        int32_t current_format = ANativeWindow_getFormat(native_window);
        ANativeWindow_setBuffersGeometry(native_window, w, h, current_format);
    }

    ctx->vo->dwidth = w;
    ctx->vo->dheight = h;
    ra_gl_ctx_resize(ctx->swapchain, w, h, 0);
    return true;
}

// Rebuild the EGL window surface onto the CURRENT native window. Used by the live surface swap:
// the decoder and GL context are untouched; only the EGLSurface (the window binding) is replaced.
static bool android_rebind_egl_surface(struct ra_ctx *ctx)
{
    struct priv *p = ctx->priv;

    ANativeWindow *nw = vo_android_native_window(ctx->vo);
    if (!nw) {
        // Surface gone (detach). For a RESIDENT launcher engine we do NOT tear the GL context down —
        // fall back to a 1x1 warm pbuffer so the context stays current and warm, ready for the next
        // window swap. (LAUNCHER_RESIDENT_MPV_WARMING_SPEC §4: teardown only on launcher exit.)
        EGLSurface old = p->egl_surface;
        const EGLint pb[] = { EGL_WIDTH, 1, EGL_HEIGHT, 1, EGL_NONE };
        EGLSurface pbuf = eglCreatePbufferSurface(p->egl_display, p->egl_config, pb);
        if (pbuf == EGL_NO_SURFACE) {
            // Could not make a warm pbuffer — unbind rather than hold a dead window.
            eglMakeCurrent(p->egl_display, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
            if (old) eglDestroySurface(p->egl_display, old);
            p->egl_surface = EGL_NO_SURFACE;
            p->egl_pbuffer_warm = false;
            return true;
        }
        eglMakeCurrent(p->egl_display, pbuf, pbuf, p->egl_context);
        if (old) eglDestroySurface(p->egl_display, old);
        p->egl_surface = pbuf;
        p->egl_pbuffer_warm = true;
        MP_INFO(ctx, "surface detached -> fell back to warm pbuffer (engine stays live)\n");
        return true;
    }

    // Reuse the SAME EGLConfig + EGLContext captured at init — only the window SURFACE is replaced.
    // Handles pbuffer->window (warm boot / re-attach) and window->window (promotion swap) identically.
    p->egl_pbuffer_warm = false;
    EGLint format = 0;
    eglGetConfigAttrib(p->egl_display, p->egl_config, EGL_NATIVE_VISUAL_ID, &format);
    ANativeWindow_setBuffersGeometry(nw, 0, 0, format);

    // Drop the old surface, create a fresh one on the new window, make it current on the SAME context.
    eglMakeCurrent(p->egl_display, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
    if (p->egl_surface) {
        eglDestroySurface(p->egl_display, p->egl_surface);
        p->egl_surface = EGL_NO_SURFACE;
    }
    p->egl_surface = eglCreateWindowSurface(p->egl_display, p->egl_config,
                                            (EGLNativeWindowType)nw, NULL);
    if (p->egl_surface == EGL_NO_SURFACE) {
        MP_FATAL(ctx, "swap: could not create EGL surface on new window\n");
        return false;
    }
    if (!eglMakeCurrent(p->egl_display, p->egl_surface, p->egl_surface, p->egl_context)) {
        MP_FATAL(ctx, "swap: failed to make new EGL surface current\n");
        return false;
    }
    return true;
}

static int android_control(struct ra_ctx *ctx, int *events, int request, void *arg)
{
    switch (request) {
    case VOCTRL_GET_DISPLAY_FPS: {
        // The display's real refresh rate (client-reported `android-display-fps`), so mpv times frames
        // to it. Unknown (0) = not implemented, exactly as before this existed.
        double fps = vo_android_display_fps(ctx->vo);
        if (fps <= 0)
            return VO_NOTIMPL;
        *(double *)arg = fps;
        return VO_TRUE;
    }
    case VOCTRL_CONTENT_FPS:
        vo_android_set_content_fps(ctx->vo, *(double *)arg);
        return VO_TRUE;
    case VOCTRL_VO_OPTS_CHANGED:
        // A new `android-display-fps` (the display mode changed) -> VO_EVENT_WIN_STATE makes vo.c
        // re-query VOCTRL_GET_DISPLAY_FPS (update_display_fps only asks after that event).
        if (vo_android_display_fps_changed(ctx->vo))
            *events |= VO_EVENT_WIN_STATE;
        // "Match frame rate" on/off from the client: re-apply or withdraw the content-rate hint now.
        vo_android_frame_rate_hint_changed(ctx->vo);
        // IPTV-first live surface swap (IPTV_FIRST_MPV_SURFACE_SPEC Pillar 1). The client changed an
        // option; if it was `wid` (the Surface), rebind the native window + EGL surface on the LIVE
        // context — no VO uninit, no decoder teardown, no black frame. vo_android_swap_surface is a
        // no-op when WinID is unchanged, so other opt changes fall through cheaply.
        if (vo_android_swap_surface(ctx->vo)) {
            if (!android_rebind_egl_surface(ctx))
                return VO_ERROR;
            // Only reconfig when there is a REAL window — a detach-to-pbuffer has no surface size and
            // vo_android_surface_size would fail. The next real surface swap reconfigs then.
            if (vo_android_native_window(ctx->vo)) {
                android_reconfig(ctx);
                *events |= VO_EVENT_RESIZE;
            }
            return VO_TRUE;
        }
        return VO_TRUE;
    }
    return VO_NOTIMPL;
}

const struct ra_ctx_fns ra_ctx_android = {
    .type           = "opengl",
    .name           = "android",
    .description    = "Android/EGL",
    .reconfig       = android_reconfig,
    .control        = android_control,
    .init           = android_init,
    .uninit         = android_uninit,
};
