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

#pragma once

#include <android/native_window_jni.h>

#include "common/common.h"

struct vo;

bool vo_android_init(struct vo *vo);
void vo_android_uninit(struct vo *vo);
ANativeWindow *vo_android_native_window(struct vo *vo);
bool vo_android_surface_size(struct vo *vo, int *w, int *h);

// IPTV-first live surface swap (IPTV_FIRST_MPV_SURFACE_SPEC Pillar 1). Returns true if the bound
// native window changed and the caller must rebuild its surface-dependent state (EGL/MediaCodec).
// Reads the CURRENT vo->opts->WinID and rebinds the ANativeWindow to it if it differs from what is
// bound now. Cheap no-op (returns false) when WinID is unchanged — so it is safe to call on every
// VOCTRL_VO_OPTS_CHANGED.
bool vo_android_swap_surface(struct vo *vo);

// DISPLAY REFRESH RATE (VOCTRL_GET_DISPLAY_FPS): the client-reported `android-display-fps`, 0 = unknown.
double vo_android_display_fps(struct vo *vo);
// True once per change of `android-display-fps` — the caller raises VO_EVENT_WIN_STATE so vo.c re-reads it.
bool vo_android_display_fps_changed(struct vo *vo);
// FRAME-RATE HINT (VOCTRL_CONTENT_FPS): remember the content rate and apply it to the bound window via
// ANativeWindow_setFrameRate (API 30+; a no-op below). 0 clears the hint.
void vo_android_set_content_fps(struct vo *vo, double fps);
// `android-frame-rate-hint` changed since last asked: re-applies (or clears) the hint on the live window.
bool vo_android_frame_rate_hint_changed(struct vo *vo);
