// Modified by XMPlayer (Xerge-xmp), 2026.

#pragma once

#include <stdint.h>

struct demux_packet;
struct mp_log;
struct mpv_global;

struct demux_cache;

// ring: 0 = append-only file (stock); otherwise the file is a ring of that many bytes (see cache.c).
struct demux_cache *demux_cache_create(struct mpv_global *global,
                                       struct mp_log *log, uint64_t ring);

int64_t demux_cache_write(struct demux_cache *cache, struct demux_packet *pkt);
struct demux_packet *demux_cache_read(struct demux_cache *cache, uint64_t pos);
uint64_t demux_cache_get_size(struct demux_cache *cache);
uint64_t demux_cache_ring(struct demux_cache *cache);
uint64_t demux_cache_record_size(struct demux_packet *dp);
uint64_t demux_cache_next_pos(struct demux_cache *cache, uint64_t need);
