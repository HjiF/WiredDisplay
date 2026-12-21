// The admin-dialog text sent to the iPad (CL-009). Built only from authd's hints: the right being
// asked for and the path of the process that asked. The right leads, because it says what the
// approval allows. An app outside the system and /Applications folders is shown with its folder
// ("Downloads/Installer"), so a copy named like a system app does not read as one.
// Pure C so it can be tested outside authd.
#ifndef WD_ADMIN_REASON_H
#define WD_ADMIN_REASON_H

#include <stdio.h>
#include <string.h>

static inline int wd_has_prefix(const char *s, const char *prefix) {
    return strncmp(s, prefix, strlen(prefix)) == 0;
}

// Writes the app label for `client_path` into `out`: the bundle or executable name, with its
// parent folder when the path is outside /System, /usr, /Library/Apple and /Applications.
static inline void wd_admin_app_label(const char *client_path, char *out, size_t out_size) {
    if (!out || out_size == 0) return;
    out[0] = '\0';
    if (!client_path || client_path[0] != '/') return;

    // The outermost bundle in the path names the app (".../Installer.app/Contents/MacOS/x").
    char path[256];
    strlcpy(path, client_path, sizeof(path));
    char *bundle_end = NULL;
    const char *suffixes[] = {".app/", ".appex/", ".bundle/"};
    for (size_t i = 0; i < sizeof(suffixes) / sizeof(suffixes[0]); i++) {
        char *hit = strstr(path, suffixes[i]);
        if (hit && (!bundle_end || hit < bundle_end)) bundle_end = hit;
    }
    if (bundle_end) {
        char *slash = strchr(bundle_end, '/');
        if (slash) *slash = '\0';
    }

    const char *base = strrchr(path, '/');
    base = base ? base + 1 : path;
    char name[64];
    strlcpy(name, base, sizeof(name));
    size_t len = strlen(name);
    if (len > 4 && strcmp(name + len - 4, ".app") == 0) name[len - 4] = '\0';
    else if (len > 6 && strcmp(name + len - 6, ".appex") == 0) name[len - 6] = '\0';
    else if (len > 7 && strcmp(name + len - 7, ".bundle") == 0) name[len - 7] = '\0';

    int system_place = wd_has_prefix(path, "/System/") || wd_has_prefix(path, "/usr/") ||
                       wd_has_prefix(path, "/Library/Apple/") || wd_has_prefix(path, "/Applications/");
    if (system_place || base == path + 1) {
        strlcpy(out, name, out_size);
        return;
    }
    // Parent folder name: the component before `base`.
    char parent[64] = {0};
    const char *end = base - 1;               // the '/' before base
    const char *start = end;
    while (start > path && *(start - 1) != '/') start--;
    size_t plen = (size_t)(end - start);
    if (plen >= sizeof(parent)) plen = sizeof(parent) - 1;
    memcpy(parent, start, plen);
    parent[plen] = '\0';
    snprintf(out, out_size, "%s/%s", parent, name);
}

static inline void wd_format_admin_reason(const char *client_path, const char *right, const char *username,
                                          char *out, size_t out_size) {
    char app[96];
    wd_admin_app_label(client_path, app, sizeof(app));
    int has_right = right && right[0];
    if (has_right && app[0]) {
        snprintf(out, out_size, "%s by %s (%s)", right, app, username);
    } else if (has_right) {
        snprintf(out, out_size, "%s (%s)", right, username);
    } else if (app[0]) {
        snprintf(out, out_size, "Admin action by %s (%s)", app, username);
    } else {
        snprintf(out, out_size, "Admin action (%s)", username);
    }
}

#endif
