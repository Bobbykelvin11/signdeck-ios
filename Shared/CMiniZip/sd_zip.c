// SignDeck zip helpers built on minizip (zlib license).
#include "sd_zip.h"
#include "zip.h"
#include "unzip.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <errno.h>
#include <time.h>
#include <dirent.h>
#include <unistd.h>
#include <sys/stat.h>
#include <sys/types.h>

#define SD_BUF (256 * 1024)

static void sd_err(char *buf, size_t len, const char *msg, const char *detail) {
    if (!buf || !len) return;
    snprintf(buf, len, "%s%s%s", msg, detail ? ": " : "", detail ? detail : "");
}

static int sd_mkdirs(const char *path) {
    char tmp[4096];
    size_t n = strlen(path);
    if (n >= sizeof(tmp)) return -1;
    memcpy(tmp, path, n + 1);
    for (size_t i = 1; i < n; i++) {
        if (tmp[i] == '/') {
            tmp[i] = 0;
            if (mkdir(tmp, 0755) != 0 && errno != EEXIST) return -1;
            tmp[i] = '/';
        }
    }
    if (mkdir(tmp, 0755) != 0 && errno != EEXIST) return -1;
    return 0;
}

static int sd_unsafe_name(const char *name) {
    if (name[0] == '/' || name[0] == '\\') return 1;
    const char *p = name;
    while (*p) {
        const char *seg = p;
        while (*p && *p != '/' && *p != '\\') p++;
        if (p - seg == 2 && seg[0] == '.' && seg[1] == '.') return 1;
        if (*p) p++;
    }
    return 0;
}

int sd_unzip(const char *zipPath, const char *outDir, char *errBuf, size_t errLen) {
    unzFile uf = unzOpen64(zipPath);
    if (!uf) { sd_err(errBuf, errLen, "Not a valid zip/IPA file", zipPath); return -1; }
    if (sd_mkdirs(outDir) != 0) { unzClose(uf); sd_err(errBuf, errLen, "Can't create folder", outDir); return -1; }
    unsigned char *buf = (unsigned char *)malloc(SD_BUF);
    int count = 0, rc = unzGoToFirstFile(uf);
    while (rc == UNZ_OK) {
        char name[4096];
        unz_file_info64 info;
        if (unzGetCurrentFileInfo64(uf, &info, name, sizeof(name), NULL, 0, NULL, 0) != UNZ_OK) {
            sd_err(errBuf, errLen, "Corrupt zip entry", NULL); count = -1; break;
        }
        if (strncmp(name, "__MACOSX/", 9) == 0) { rc = unzGoToNextFile(uf); continue; }
        if (sd_unsafe_name(name)) { sd_err(errBuf, errLen, "Unsafe path in archive", name); count = -1; break; }
        char full[8192];
        snprintf(full, sizeof(full), "%s/%s", outDir, name);
        size_t nl = strlen(name);
        unsigned long hostOS = info.version >> 8;
        unsigned long mode = (hostOS == 3 || hostOS == 19) ? (info.external_fa >> 16) & 0xFFFF : 0;
        int isDir = nl > 0 && (name[nl - 1] == '/' || name[nl - 1] == '\\');
        if (isDir || S_ISDIR(mode)) {
            if (sd_mkdirs(full) != 0) { sd_err(errBuf, errLen, "Can't create folder", full); count = -1; break; }
            count++;
            rc = unzGoToNextFile(uf);
            continue;
        }
        char parent[8192];
        snprintf(parent, sizeof(parent), "%s", full);
        char *slash = strrchr(parent, '/');
        if (slash) { *slash = 0; if (sd_mkdirs(parent) != 0) { sd_err(errBuf, errLen, "Can't create folder", parent); count = -1; break; } }
        if (unzOpenCurrentFile(uf) != UNZ_OK) { sd_err(errBuf, errLen, "Can't read entry", name); count = -1; break; }
        if (S_ISLNK(mode)) {
            char target[4096];
            int n = unzReadCurrentFile(uf, target, sizeof(target) - 1);
            unzCloseCurrentFile(uf);
            if (n < 0) { sd_err(errBuf, errLen, "Can't read link", name); count = -1; break; }
            target[n] = 0;
            if (target[0] == '/' || sd_unsafe_name(target)) {
                // Relative links like ../Current are normal inside frameworks; only reject absolute ones.
                if (target[0] == '/') { sd_err(errBuf, errLen, "Unsafe symlink", name); count = -1; break; }
            }
            unlink(full);
            if (symlink(target, full) != 0) { sd_err(errBuf, errLen, "Can't create symlink", name); count = -1; break; }
            count++;
            rc = unzGoToNextFile(uf);
            continue;
        }
        FILE *f = fopen(full, "wb");
        if (!f) { unzCloseCurrentFile(uf); sd_err(errBuf, errLen, "Can't write file", full); count = -1; break; }
        int n, failed = 0;
        while ((n = unzReadCurrentFile(uf, buf, SD_BUF)) > 0) {
            if (fwrite(buf, 1, (size_t)n, f) != (size_t)n) { failed = 1; break; }
        }
        fclose(f);
        if (n < 0 || failed || unzCloseCurrentFile(uf) != UNZ_OK) {
            sd_err(errBuf, errLen, "Can't extract (CRC or disk error)", name); count = -1; break;
        }
        if (mode & 0777) chmod(full, (mode_t)(mode & 0777));
        count++;
        rc = unzGoToNextFile(uf);
    }
    free(buf);
    unzClose(uf);
    return count;
}

static void sd_fill_time(zip_fileinfo *zi, time_t t) {
    struct tm tmv;
    localtime_r(&t, &tmv);
    zi->tmz_date.tm_sec = (unsigned)tmv.tm_sec;
    zi->tmz_date.tm_min = (unsigned)tmv.tm_min;
    zi->tmz_date.tm_hour = (unsigned)tmv.tm_hour;
    zi->tmz_date.tm_mday = (unsigned)tmv.tm_mday;
    zi->tmz_date.tm_mon = (unsigned)tmv.tm_mon;
    zi->tmz_date.tm_year = (unsigned)(tmv.tm_year + 1900);
}

static int sd_add_entry(zipFile zf, const char *full, const char *name, const struct stat *st,
                        int level, unsigned char *buf, char *errBuf, size_t errLen) {
    zip_fileinfo zi;
    memset(&zi, 0, sizeof(zi));
    sd_fill_time(&zi, st->st_mtime);
    zi.external_fa = ((unsigned long)st->st_mode & 0xFFFF) << 16;
    int isDir = S_ISDIR(st->st_mode);
    int isLink = S_ISLNK(st->st_mode);
    int method = (isDir || isLink || level == 0) ? 0 : Z_DEFLATED;
    // version made by: 3 (UNIX) << 8 | 20, so unzip tools restore modes and symlinks
    if (zipOpenNewFileInZip4_64(zf, name, &zi, NULL, 0, NULL, 0, NULL, method, level, 0,
                                -MAX_WBITS, DEF_MEM_LEVEL, Z_DEFAULT_STRATEGY, NULL, 0,
                                (3 << 8) | 20, 0, 1) != ZIP_OK) {
        sd_err(errBuf, errLen, "Can't add entry", name);
        return -1;
    }
    int ok = 1;
    if (isLink) {
        char target[4096];
        ssize_t n = readlink(full, target, sizeof(target));
        if (n < 0 || zipWriteInFileInZip(zf, target, (unsigned)n) != ZIP_OK) ok = 0;
    } else if (!isDir) {
        FILE *f = fopen(full, "rb");
        if (!f) ok = 0;
        else {
            size_t n;
            while ((n = fread(buf, 1, SD_BUF, f)) > 0) {
                if (zipWriteInFileInZip(zf, buf, (unsigned)n) != ZIP_OK) { ok = 0; break; }
            }
            fclose(f);
        }
    }
    zipCloseFileInZip(zf);
    if (!ok) { sd_err(errBuf, errLen, "Can't read file", full); return -1; }
    return 1;
}

static int sd_walk(zipFile zf, const char *full, const char *name, int level, unsigned char *buf,
                   char *errBuf, size_t errLen) {
    struct stat st;
    if (lstat(full, &st) != 0) { sd_err(errBuf, errLen, "Missing", full); return -1; }
    if (S_ISDIR(st.st_mode)) {
        char dname[8192];
        snprintf(dname, sizeof(dname), "%s/", name);
        int total = sd_add_entry(zf, full, dname, &st, level, buf, errBuf, errLen);
        if (total < 0) return -1;
        DIR *d = opendir(full);
        if (!d) { sd_err(errBuf, errLen, "Can't open folder", full); return -1; }
        struct dirent *e;
        while ((e = readdir(d)) != NULL) {
            if (strcmp(e->d_name, ".") == 0 || strcmp(e->d_name, "..") == 0) continue;
            if (strcmp(e->d_name, ".DS_Store") == 0) continue;
            char cf[8192], cn[8192];
            snprintf(cf, sizeof(cf), "%s/%s", full, e->d_name);
            snprintf(cn, sizeof(cn), "%s/%s", name, e->d_name);
            int n = sd_walk(zf, cf, cn, level, buf, errBuf, errLen);
            if (n < 0) { closedir(d); return -1; }
            total += n;
        }
        closedir(d);
        return total;
    }
    return sd_add_entry(zf, full, name, &st, level, buf, errBuf, errLen);
}

int sd_zip_dir(const char *baseDir, const char *rootName, const char *zipPath, int level,
               char *errBuf, size_t errLen) {
    if (level < 0) level = 0;
    if (level > 9) level = 9;
    unlink(zipPath);
    zipFile zf = zipOpen64(zipPath, APPEND_STATUS_CREATE);
    if (!zf) { sd_err(errBuf, errLen, "Can't create zip", zipPath); return -1; }
    unsigned char *buf = (unsigned char *)malloc(SD_BUF);
    char full[8192];
    snprintf(full, sizeof(full), "%s/%s", baseDir, rootName);
    int n = sd_walk(zf, full, rootName, level, buf, errBuf, errLen);
    free(buf);
    if (zipClose(zf, NULL) != ZIP_OK && n >= 0) { sd_err(errBuf, errLen, "Can't finish zip", zipPath); n = -1; }
    if (n < 0) unlink(zipPath);
    return n;
}

long sd_unzip_read_entry(const char *zipPath, const char *entryName, unsigned char **outData) {
    *outData = NULL;
    unzFile uf = unzOpen64(zipPath);
    if (!uf) return -1;
    if (unzLocateFile(uf, entryName, 1) != UNZ_OK) { unzClose(uf); return -1; }
    unz_file_info64 info;
    if (unzGetCurrentFileInfo64(uf, &info, NULL, 0, NULL, 0, NULL, 0) != UNZ_OK || info.uncompressed_size > (200u << 20)) {
        unzClose(uf); return -1;
    }
    if (unzOpenCurrentFile(uf) != UNZ_OK) { unzClose(uf); return -1; }
    unsigned char *data = (unsigned char *)malloc((size_t)info.uncompressed_size + 1);
    long got = 0;
    int n;
    while (got < (long)info.uncompressed_size && (n = unzReadCurrentFile(uf, data + got, (unsigned)(info.uncompressed_size - got))) > 0) got += n;
    unzCloseCurrentFile(uf);
    unzClose(uf);
    if (got != (long)info.uncompressed_size) { free(data); return -1; }
    *outData = data;
    return got;
}
