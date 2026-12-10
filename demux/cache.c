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

#include <errno.h>
#include <inttypes.h>
#include <fcntl.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/types.h>

#include "cache.h"
#include "mpv/client.h"
#include "osdep/threads.h"
#include "common/msg.h"
#include "common/av_common.h"
#include "demux.h"
#include "demux/packet_pool.h"
#include "misc/io_utils.h"
#include "options/path.h"
#include "options/m_config.h"
#include "options/m_option.h"
#include "osdep/io.h"

// XMP: the host application's storage for a cache file that is not in a local folder (timeshift on a NAS):
// a --demuxer-cache-dir of "xmpring://<id>" opens through these. See mpv_xmp_set_cache_io() in client.h.
static mp_static_mutex xmp_io_lock = MP_STATIC_MUTEX_INITIALIZER;
static mpv_xmp_cache_io xmp_io;
static bool xmp_io_set;

void mpv_xmp_set_cache_io(const mpv_xmp_cache_io *io)
{
    mp_mutex_lock(&xmp_io_lock);
    xmp_io_set = io && io->open && io->pwrite && io->pread && io->close;
    if (xmp_io_set)
        xmp_io = *io;
    mp_mutex_unlock(&xmp_io_lock);
}

static bool xmp_io_get(mpv_xmp_cache_io *out)
{
    mp_mutex_lock(&xmp_io_lock);
    bool ok = xmp_io_set;
    if (ok)
        *out = xmp_io;
    mp_mutex_unlock(&xmp_io_lock);
    return ok;
}

struct demux_cache_opts {
    char *cache_dir;
    int unlink_files;
};

#define OPT_BASE_STRUCT struct demux_cache_opts

const struct m_sub_options demux_cache_conf = {
    .opts = (const struct m_option[]){
        {"demuxer-cache-dir", OPT_STRING(cache_dir), .flags = M_OPT_FILE},
        {"demuxer-cache-unlink-files", OPT_CHOICE(unlink_files,
            {"immediate", 2}, {"whendone", 1}, {"no", 0}),
        },
        {0}
    },
    .size = sizeof(struct demux_cache_opts),
    .defaults = &(const struct demux_cache_opts){
        .unlink_files = 2,
    },
    .change_flags = UPDATE_DEMUXER,
};

struct demux_cache {
    struct mp_log *log;
    struct demux_packet_pool *packet_pool;
    struct demux_cache_opts *opts;

    char *filename;
    bool need_unlink;
    int fd;
    int64_t file_pos;
    uint64_t file_size;

    // RING MODE (XMP, timeshift). 0 = the stock append-only file. Otherwise the file never grows past
    // this many bytes: records are written at a LOGICAL position that only ever increases, and live
    // at (logical % ring) on disk. A record never straddles the end — one that would not fit in the
    // tail starts the next lap at 0, and the skipped tail is simply part of the lap. Freeing space is
    // the demuxer's job (it prunes the oldest packets before their bytes come round again, see
    // demux.c); this file only places records and refuses to hand back one that was written over.
    uint64_t ring;
    uint64_t next_lpos;         // ring: logical position of the next record

    // XMP: a cache file the host application holds (an "xmpring://" location): every read and write goes
    // through `io` at file_pos instead of the fd.
    mpv_xmp_cache_io io;
    void *io_handle;
};

struct pkt_header {
    // The record's own logical position. demux_cache_read() checks it, so a record whose bytes were
    // ever reused is refused instead of being decoded as another packet's data.
    uint64_t lpos;
    uint32_t data_len;
    uint32_t av_flags;
    uint32_t num_sd;
    uint32_t pad;
};

struct sd_header {
    uint32_t av_type;
    uint32_t len;
};

static void cache_destroy(void *p)
{
    struct demux_cache *cache = p;

    if (cache->io_handle) {
        cache->io.close(cache->io_handle);
        cache->io_handle = NULL;
        return;
    }

    if (cache->fd >= 0)
        close(cache->fd);

    if (cache->need_unlink && cache->opts->unlink_files >= 1) {
        if (unlink(cache->filename))
            MP_ERR(cache, "Failed to delete cache temporary file.\n");
    }
}

// Create a cache. This also initializes the cache file from the options. The
// log parameter must stay valid until demux_cache is destroyed.
// Free with talloc_free().
struct demux_cache *demux_cache_create(struct mpv_global *global,
                                       struct mp_log *log, uint64_t ring)
{
    struct demux_cache *cache = talloc_zero(NULL, struct demux_cache);
    talloc_set_destructor(cache, cache_destroy);
    cache->opts = mp_get_config_group(cache, global, &demux_cache_conf);
    cache->log = log;
    cache->packet_pool = demux_packet_pool_get(global);
    cache->fd = -1;
    cache->ring = ring;

    char *cache_dir = cache->opts->cache_dir;

    // XMP: a location the host application holds (timeshift on a NAS). Ring mode only — the ring bounds the
    // file, so the share never fills with an endless append.
    if (cache_dir && strncmp(cache_dir, "xmpring://", 10) == 0) {
        if (!ring) {
            MP_ERR(cache, "An application cache location needs --demuxer-cache-ring.\n");
            goto fail;
        }
        if (!xmp_io_get(&cache->io)) {
            MP_ERR(cache, "No storage for cache location %s.\n", cache_dir);
            goto fail;
        }
        // (cache->io.open): on Windows osdep/io.h has `#define open(...) mp_open(...)`, which turned the member call into
        // cache->io.mp_open and broke the Windows build — the parentheses keep the function-like macro from expanding.
        cache->io_handle = (cache->io.open)(cache_dir, ring);
        if (!cache->io_handle) {
            MP_ERR(cache, "Failed to open cache location %s.\n", cache_dir);
            goto fail;
        }
        cache->file_pos = 0;
        MP_VERBOSE(cache, "Cache ring of %"PRIu64" bytes at %s.\n", ring, cache_dir);
        return cache;
    }

    if (cache_dir && cache_dir[0]) {
        cache_dir = mp_get_user_path(NULL, global, cache_dir);
    } else {
        cache_dir = mp_find_user_file(NULL, global, "cache", "");
    }

    if (!cache_dir || !cache_dir[0])
        goto fail;

    mp_mkdirp(cache_dir);
    cache->filename = mp_path_join(cache, cache_dir, "mpv-cache-XXXXXX.dat");
    cache->fd = mp_mkostemps(cache->filename, 4, O_CLOEXEC);
    talloc_free(cache_dir);
    if (cache->fd < 0) {
        MP_ERR(cache, "Failed to create cache temporary file.\n");
        goto fail;
    }
    cache->need_unlink = true;
    if (cache->opts->unlink_files >= 2) {
        if (unlink(cache->filename)) {
            MP_ERR(cache, "Failed to unlink cache temporary file after creation.\n");
        } else {
            cache->need_unlink = false;
        }
    }

    return cache;
fail:
    talloc_free(cache);
    return NULL;
}

uint64_t demux_cache_get_size(struct demux_cache *cache)
{
    return cache->file_size;
}

uint64_t demux_cache_ring(struct demux_cache *cache)
{
    return cache->ring;
}

uint64_t demux_cache_record_size(struct demux_packet *dp)
{
    uint64_t size = sizeof(struct pkt_header) + dp->len;
    for (int n = 0; n < dp->avpacket->side_data_elems; n++)
        size += sizeof(struct sd_header) + dp->avpacket->side_data[n].size;
    return size;
}

// Logical position a record of `need` bytes would be written at (ring mode), counting a lap-start skip.
// need == 0: the write head itself. Append mode: the end of the file.
uint64_t demux_cache_next_pos(struct demux_cache *cache, uint64_t need)
{
    if (!cache->ring)
        return cache->file_size;
    uint64_t lpos = cache->next_lpos;
    uint64_t phys = lpos % cache->ring;
    if (need && phys + need > cache->ring)
        lpos += cache->ring - phys;
    return lpos;
}

static bool do_seek(struct demux_cache *cache, uint64_t pos)
{
    if (cache->file_pos == pos)
        return true;

    if (cache->io_handle) {         // positioned I/O: the position is ours to keep
        cache->file_pos = pos;
        return true;
    }

    off_t res = lseek(cache->fd, pos, SEEK_SET);

    if (res == (off_t)-1) {
        MP_ERR(cache, "Failed to seek in cache file.\n");
        cache->file_pos = -1;
    } else {
        cache->file_pos = res;
    }

    return cache->file_pos >= 0;
}

static bool write_raw(struct demux_cache *cache, void *ptr, size_t len)
{
    ssize_t res = cache->io_handle
        ? (ssize_t)cache->io.pwrite(cache->io_handle, ptr, len, (uint64_t)cache->file_pos)
        : write(cache->fd, ptr, len);

    if (res < 0) {
        MP_ERR(cache, "Failed to write to cache file: %s\n", mp_strerror(errno));
        return false;
    }

    cache->file_pos += res;
    cache->file_size = MPMAX(cache->file_size, cache->file_pos);

    // Should never happen, unless the disk is full, or someone succeeded to
    // trick us to write into a pipe or a socket.
    if (res != len) {
        MP_ERR(cache, "Could not write all data.\n");
        return false;
    }

    return true;
}

static bool read_raw(struct demux_cache *cache, void *ptr, size_t len)
{
    ssize_t res = cache->io_handle
        ? (ssize_t)cache->io.pread(cache->io_handle, ptr, len, (uint64_t)cache->file_pos)
        : read(cache->fd, ptr, len);

    if (res < 0) {
        MP_ERR(cache, "Failed to read cache file: %s\n", mp_strerror(errno));
        return false;
    }

    cache->file_pos += res;

    // Should never happen, unless the file was cut short, or someone succeeded
    // to rick us to write into a pipe or a socket.
    if (res != len) {
        MP_ERR(cache, "Could not read all data.\n");
        return false;
    }

    return true;
}

// Serialize a packet to the cache file. Returns the packet position, which can
// be passed to demux_cache_read() to read the packet again.
// Returns a negative value on errors, i.e. writing the file failed.
int64_t demux_cache_write(struct demux_cache *cache, struct demux_packet *dp)
{
    mp_assert(dp->avpacket);

    // AV_PKT_FLAG_TRUSTED usually means there are embedded pointers and such
    // in the packet data. The pointer will become invalid if the packet is
    // unreferenced.
    if (dp->avpacket->flags & AV_PKT_FLAG_TRUSTED) {
        MP_ERR(cache, "Cannot serialize this packet to cache file.\n");
        return -1;
    }

    mp_assert(!dp->is_cached);
    mp_assert(!dp->is_wrapped_avframe);
    mp_assert(dp->len <= INT32_MAX);
    mp_assert(dp->avpacket->flags >= 0 && dp->avpacket->flags <= INT32_MAX);
    mp_assert(dp->avpacket->side_data_elems >= 0 &&
           dp->avpacket->side_data_elems <= INT32_MAX);

    uint64_t need = demux_cache_record_size(dp);
    uint64_t pos = demux_cache_next_pos(cache, need);
    if (cache->ring && need > cache->ring) {
        MP_ERR(cache, "Packet larger than the cache ring.\n");
        return -1;
    }

    if (!do_seek(cache, cache->ring ? pos % cache->ring : pos))
        return -1;

    struct pkt_header hd = {
        .lpos = pos,
        .data_len  = dp->len,
        .av_flags = dp->avpacket->flags,
        .num_sd = dp->avpacket->side_data_elems,
    };

    if (!write_raw(cache, &hd, sizeof(hd)))
        goto fail;

    if (!write_raw(cache, dp->buffer, dp->len))
        goto fail;

    // The handling of FFmpeg side data requires an extra long comment to
    // explain why this code is fragile and insane.
    // FFmpeg packet side data is per-packet out of band data, that contains
    // further information for the decoder (extra metadata and such), which is
    // not part of the codec itself and thus isn't contained in the packet
    // payload. All types use a flat byte array. The format of this byte array
    // is non-standard and FFmpeg-specific, and depends on the side data type
    // field. The side data type is of course a FFmpeg ABI artifact.
    // In some cases, the format is described as fixed byte layout. In others,
    // it contains a struct, i.e. is bound to FFmpeg ABI. Some newer types make
    // the format explicitly internal (and _not_ part of the ABI), and you need
    // to use separate accessors to turn it into complex data structures.
    // As of now, FFmpeg fortunately adheres to the idea that side data can not
    // contain embedded pointers (due to API rules, but also because they forgot
    // adding a refcount field, and can't change this until they break ABI).
    // We rely on this. We hope that FFmpeg won't silently change their
    // semantics, and add refcounting and embedded pointers. This way we can
    // for example dump the data in a disk cache, even though we can't use the
    // data from another process or if this process is restarted (unless we're
    // absolutely sure the FFmpeg internals didn't change). The data has to be
    // treated as a memory dump.
    for (int n = 0; n < dp->avpacket->side_data_elems; n++) {
        AVPacketSideData *sd = &dp->avpacket->side_data[n];

        mp_assert(sd->size <= INT32_MAX);
        mp_assert(sd->type >= 0 && sd->type <= INT32_MAX);

        struct sd_header sd_hd = {
            .av_type = sd->type,
            .len = sd->size,
        };

        if (!write_raw(cache, &sd_hd, sizeof(sd_hd)))
            goto fail;
        if (!write_raw(cache, sd->data, sd->size))
            goto fail;
    }

    if (cache->ring)
        cache->next_lpos = pos + need;
    return pos;

fail:
    if (cache->ring) {
        // The write head does not move: the next record goes to the same place. Whatever was partly
        // written there carries no valid header for any position a packet will ask for.
        cache->file_pos = -1;
        return -1;
    }
    // Reset file_size (try not to append crap forever).
    do_seek(cache, pos);
    cache->file_size = cache->file_pos;
    return -1;
}

struct demux_packet *demux_cache_read(struct demux_cache *cache, uint64_t pos)
{
    if (!do_seek(cache, cache->ring ? pos % cache->ring : pos))
        return NULL;

    struct pkt_header hd;

    if (!read_raw(cache, &hd, sizeof(hd)))
        return NULL;

    if (hd.lpos != pos) {
        MP_ERR(cache, "Cache record at %"PRIu64" was overwritten.\n", pos);
        return NULL;
    }

    struct demux_packet *dp = new_demux_packet(cache->packet_pool, hd.data_len);
    if (!dp)
        goto fail;

    if (!read_raw(cache, dp->buffer, dp->len))
        goto fail;

    dp->avpacket->flags = hd.av_flags;

    for (uint32_t n = 0; n < hd.num_sd; n++) {
        struct sd_header sd_hd;

        if (!read_raw(cache, &sd_hd, sizeof(sd_hd)))
            goto fail;

        if (sd_hd.len > INT_MAX)
            goto fail;

        uint8_t *sd = av_packet_new_side_data(dp->avpacket, sd_hd.av_type,
                                              sd_hd.len);
        if (!sd)
            goto fail;

        if (!read_raw(cache, sd, sd_hd.len))
            goto fail;
    }

    return dp;

fail:
    talloc_free(dp);
    return NULL;
}
