#ifndef IPREVIEW_METADATA_H
#define IPREVIEW_METADATA_H

#include <stddef.h>
#include <stdint.h>

#if defined(_WIN32) && defined(IPREVIEW_METADATA_BUILD)
#define IPREVIEW_METADATA_API __declspec(dllexport)
#else
#define IPREVIEW_METADATA_API
#endif

#ifdef __cplusplus
extern "C" {
#endif

typedef struct IPMetadata IPMetadata;
typedef int (*IPMetadataRead)(void *context, uint64_t offset, uint8_t *bytes, size_t count);
typedef int (*IPMetadataWrite)(void *context, const uint8_t *bytes, size_t count);

// Callbacks return zero on success. Results: 0 success, 1 unsupported structure,
// 2 invalid text/size, 3 I/O failure. Format is a lowercase extension without its dot.
IPREVIEW_METADATA_API int ip_metadata_open(const char *format, uint64_t size, IPMetadataRead read,
                                           void *context, IPMetadata **result);
IPREVIEW_METADATA_API void ip_metadata_close(IPMetadata *metadata);
IPREVIEW_METADATA_API const char *ip_metadata_title(const IPMetadata *metadata);
IPREVIEW_METADATA_API const char *ip_metadata_artist(const IPMetadata *metadata);
// Null title and artist emit a canonical stream containing the unchanged document material.
IPREVIEW_METADATA_API int ip_metadata_render(const IPMetadata *metadata, const char *title, const char *artist,
                                             IPMetadataRead read, void *input,
                                             IPMetadataWrite write, void *output);

typedef struct {
    uint64_t offset;
    uint64_t length;
} IPVideoArtworkRange;

// Returns up to eight JPEG or PNG cover ranges in priority order, or zero on absence or failure.
// Each range is at most 16 MiB. The caller can try the next range if image decoding fails.
IPREVIEW_METADATA_API size_t ip_video_artwork(const char *format, uint64_t size, IPMetadataRead read,
                                             void *context, IPVideoArtworkRange *ranges, size_t capacity);

#ifdef __cplusplus
}
#endif
#endif
