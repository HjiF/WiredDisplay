// Which processes may start IO on the hidden "iPad Speaker Tap" and "iPad Microphone Feed"
// devices (CL-020). Being hidden only keeps them out of menus; any process could still open
// them by UID, record what apps play to the iPad, or feed a fake microphone signal. The driver
// therefore lets a client start IO on a hidden device only when coreaudiod reports the
// WiredDisplay host's bundle ID for it.
//
// coreaudiod takes the bundle ID from the client process. A process that is not sandboxed
// can claim any bundle ID, so this narrows who can use the devices rather than proving the
// caller; recording the tap still needs the microphone permission, and the host is the only
// signed app that ships with this name.
//
// Pure C with no allocation, so the policy can be tested outside coreaudiod. Callers hold their
// own lock around the table; the IO path never touches it.
#ifndef WD_AUDIO_CLIENT_POLICY_H
#define WD_AUDIO_CLIENT_POLICY_H

#include <stdbool.h>
#include <stdint.h>
#include <string.h>

#define WD_CLIENT_TABLE_CAPACITY 64u
#define WD_MAX_HOST_BUNDLE_IDS 4u
#define WD_BUNDLE_ID_BYTES 256u
#define WD_DEFAULT_HOST_BUNDLE_ID "dev.wireddisplay.host"

typedef struct {
    uint32_t clientID;
    uint32_t device;
    bool trusted;
    bool used;
} WDClientEntry;

typedef struct {
    WDClientEntry entries[WD_CLIENT_TABLE_CAPACITY];
} WDClientTable;

typedef struct {
    char ids[WD_MAX_HOST_BUNDLE_IDS][WD_BUNDLE_ID_BYTES];
    uint32_t count;
} WDHostBundleIDs;

static inline void wd_host_ids_reset(WDHostBundleIDs *ids) {
    memset(ids, 0, sizeof(*ids));
    strncpy(ids->ids[0], WD_DEFAULT_HOST_BUNDLE_ID, WD_BUNDLE_ID_BYTES - 1);
    ids->count = 1;
}

// Adds one more allowed bundle ID (the build's own host ID). Empty, oversized or duplicate
// values and a full list are ignored.
static inline void wd_host_ids_add(WDHostBundleIDs *ids, const char *bundleID) {
    if (!bundleID || !bundleID[0] || strlen(bundleID) >= WD_BUNDLE_ID_BYTES) return;
    for (uint32_t i = 0; i < ids->count; i++) {
        if (strcmp(ids->ids[i], bundleID) == 0) return;
    }
    if (ids->count >= WD_MAX_HOST_BUNDLE_IDS) return;
    strncpy(ids->ids[ids->count], bundleID, WD_BUNDLE_ID_BYTES - 1);
    ids->count++;
}

// Exact, case-sensitive match. A missing bundle ID (a command-line tool) never matches.
static inline bool wd_host_ids_contains(const WDHostBundleIDs *ids, const char *bundleID) {
    if (!bundleID || !bundleID[0]) return false;
    for (uint32_t i = 0; i < ids->count; i++) {
        if (strcmp(ids->ids[i], bundleID) == 0) return true;
    }
    return false;
}

// Records a client of `device`. Returns false when the table is full; the caller then refuses
// the client on a hidden device, so a flood of clients can never push the host out.
static inline bool wd_clients_add(WDClientTable *t, uint32_t device, uint32_t clientID, bool trusted) {
    WDClientEntry *free_slot = NULL;
    for (uint32_t i = 0; i < WD_CLIENT_TABLE_CAPACITY; i++) {
        WDClientEntry *e = &t->entries[i];
        if (e->used && e->device == device && e->clientID == clientID) {
            e->trusted = trusted;
            return true;
        }
        if (!e->used && !free_slot) free_slot = e;
    }
    if (!free_slot) return false;
    free_slot->used = true;
    free_slot->device = device;
    free_slot->clientID = clientID;
    free_slot->trusted = trusted;
    return true;
}

static inline void wd_clients_remove(WDClientTable *t, uint32_t device, uint32_t clientID) {
    for (uint32_t i = 0; i < WD_CLIENT_TABLE_CAPACITY; i++) {
        WDClientEntry *e = &t->entries[i];
        if (e->used && e->device == device && e->clientID == clientID) {
            memset(e, 0, sizeof(*e));
            return;
        }
    }
}

// True only for a client that was added for this device with the host's bundle ID.
static inline bool wd_clients_is_trusted(const WDClientTable *t, uint32_t device, uint32_t clientID) {
    for (uint32_t i = 0; i < WD_CLIENT_TABLE_CAPACITY; i++) {
        const WDClientEntry *e = &t->entries[i];
        if (e->used && e->device == device && e->clientID == clientID) return e->trusted;
    }
    return false;
}

#endif
