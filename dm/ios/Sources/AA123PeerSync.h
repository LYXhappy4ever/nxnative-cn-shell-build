#pragma once
#ifdef __cplusplus
extern "C" {
#endif

// status callback: kind: 0=progress, 1=done/success, -1=error/cancelled
typedef void (*aa123_peer_cb)(const char *msg, int kind);

// Start broadcasting & sending local systemdata to a nearby receiver (Wi-Fi / Bluetooth via MultipeerConnectivity).
// targetIsMobile: 1 for App Store iOS (1,492,016 B), 0 for Switch nxnative (1,492,008 B).
void aa123_peer_send(const char *save_path, int local_is_mobile, aa123_peer_cb cb);

// Start searching for a nearby sender, receive its systemdata, auto-convert between Switch <-> iOS format, backup old save, and write.
void aa123_peer_receive(const char *save_path, int local_is_mobile, aa123_peer_cb cb);

// Cancel any active send/receive session.
void aa123_peer_cancel(void);

// Convenience wrappers for Switch nxnative (reads/writes Documents/save/systemdata and shows front_save_sync_toast)
void dm_peer_sync_send(void);
void dm_peer_sync_receive(void);
void dm_peer_sync_cancel(void);

#ifdef __cplusplus
}
#endif
