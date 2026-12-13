#include <sys/types.h>
#include <sys/stat.h>

#include "../libarchive/libarchive/archive.h"
#include "../libarchive/libarchive/archive_entry.h"

static inline int aidoku_archive_entry_is_regular(struct archive_entry *entry) {
    return archive_entry_filetype(entry) == AE_IFREG;
}
