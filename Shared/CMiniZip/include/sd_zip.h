// SignDeck zip helpers over minizip (zlib license). Used for IPA unzip / re-zip.
#ifndef SD_ZIP_H
#define SD_ZIP_H
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Extracts zipPath into outDir (created if needed). Keeps unix permissions and symlinks,
/// refuses entries that escape outDir. Returns the number of entries extracted, or -1 on error.
int sd_unzip(const char *zipPath, const char *outDir, char *errBuf, size_t errLen);

/// Zips baseDir/rootName (recursively) into zipPath with entry names starting at rootName/.
/// level 0-9. Returns the number of entries written, or -1 on error.
int sd_zip_dir(const char *baseDir, const char *rootName, const char *zipPath, int level,
               char *errBuf, size_t errLen);

/// Reads one entry fully into a malloc'd buffer (caller frees). Returns size or -1.
long sd_unzip_read_entry(const char *zipPath, const char *entryName, unsigned char **outData);

#ifdef __cplusplus
}
#endif
#endif
