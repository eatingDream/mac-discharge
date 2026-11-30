#include "smc_bridge.h"

#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <IOKit/IOMessage.h>
#include <IOKit/ps/IOPowerSources.h>
#include <IOKit/pwr_mgt/IOPMLib.h>
#include <errno.h>
#include <fcntl.h>
#include <mach/message.h>
#include <math.h>
#include <pthread.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/sysctl.h>
#include <sys/un.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

#define KERNEL_INDEX_SMC 2
#define SMC_CMD_READ_BYTES 5
#define SMC_CMD_WRITE_BYTES 6
#define SMC_CMD_READ_KEYINFO 9
#define SMC_KEYINFO_CACHE_CAP 32

typedef struct {
    char major;
    char minor;
    char build;
    char reserved[1];
    UInt16 release;
} SMCKeyData_vers_t;

typedef struct {
    UInt16 version;
    UInt16 length;
    UInt32 cpuPLimit;
    UInt32 gpuPLimit;
    UInt32 memPLimit;
} SMCKeyData_pLimitData_t;

typedef struct {
    UInt32 dataSize;
    UInt32 dataType;
    char dataAttributes;
} SMCKeyData_keyInfo_t;

typedef struct {
    UInt32 key;
    SMCKeyData_vers_t vers;
    SMCKeyData_pLimitData_t pLimitData;
    SMCKeyData_keyInfo_t keyInfo;
    char result;
    char status;
    char data8;
    UInt32 data32;
    uint8_t bytes[32];
} SMCKeyData_t;

typedef struct {
    const char *key;
    uint8_t disable_val;
    uint8_t enable_val;
} adapter_candidate_t;

static const adapter_candidate_t kAdapterCandidates[] = {
    {"CHIE", 0x08, 0x00},
    {"CH0I", 0x01, 0x00},
    {"CH0J", 0x01, 0x00},
};
enum { kAdapterCandidateCount = sizeof(kAdapterCandidates) / sizeof(kAdapterCandidates[0]) };

typedef struct {
    const char *key;
    uint8_t inhibit_mask;
    bool allow_4byte;
} inhibit_candidate_t;

static const inhibit_candidate_t kInhibitCandidates[] = {
    {"CH0C", 0x01, false},
    {"CH0B", 0x02, false},
    {"CHTE", 0x01, true},
};
enum { kInhibitCandidateCount = sizeof(kInhibitCandidates) / sizeof(kInhibitCandidates[0]) };

typedef struct {
    UInt32 key;
    SMCKeyData_keyInfo_t info;
} smc_keyinfo_entry_t;

typedef struct {
    io_connect_t conn;
    smc_keyinfo_entry_t entries[SMC_KEYINFO_CACHE_CAP];
    size_t count;

    bool adapter_probed;
    uint8_t readable_adapter_mask;
    int pinned_adapter_idx;

    bool inhibit_probed;
    uint8_t readable_inhibit_mask;
    int pinned_inhibit_idx;
} smc_conn_cache_t;

typedef struct {
    bool valid;
    bool plugged;
    int32_t ac_port;
    int32_t pd_rev;
    bool is_magsafe3;
} usb_pd_sop_cache_t;

static pthread_mutex_t g_cache_mu = PTHREAD_MUTEX_INITIALIZER;
static smc_conn_cache_t g_conn_cache = {0};
static usb_pd_sop_cache_t g_pd_cache = {0};
static io_service_t g_batt_svc = IO_OBJECT_NULL;
static io_service_t g_batt_pack_svc = IO_OBJECT_NULL;
static io_service_t g_pm_root_svc = IO_OBJECT_NULL;

static UInt32 str_to_key(const char *s) {
    return ((UInt32)(uint8_t)s[0] << 24) |
           ((UInt32)(uint8_t)s[1] << 16) |
           ((UInt32)(uint8_t)s[2] << 8)  |
           ((UInt32)(uint8_t)s[3]);
}

static void release_cached_iokit_services_locked(void) {
    if (g_batt_svc != IO_OBJECT_NULL) {
        IOObjectRelease(g_batt_svc);
        g_batt_svc = IO_OBJECT_NULL;
    }
    if (g_batt_pack_svc != IO_OBJECT_NULL) {
        IOObjectRelease(g_batt_pack_svc);
        g_batt_pack_svc = IO_OBJECT_NULL;
    }
    if (g_pm_root_svc != IO_OBJECT_NULL) {
        IOObjectRelease(g_pm_root_svc);
        g_pm_root_svc = IO_OBJECT_NULL;
    }
    memset(&g_pd_cache, 0, sizeof(g_pd_cache));
}

static void reset_conn_cache_locked(io_connect_t conn) {
    memset(&g_conn_cache, 0, sizeof(g_conn_cache));
    g_conn_cache.conn = conn;
    g_conn_cache.pinned_adapter_idx = -1;
    g_conn_cache.pinned_inhibit_idx = -1;
}

static io_service_t get_cached_service_locked(io_service_t *slot, const char *service_name) {
    if (*slot == IO_OBJECT_NULL) {
        *slot = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(service_name));
    }
    if (*slot != IO_OBJECT_NULL) {
        IOObjectRetain(*slot);
    }
    return *slot;
}

static void invalidate_cached_service_locked(io_service_t *slot, io_service_t failed_svc) {
    if (*slot != IO_OBJECT_NULL && *slot == failed_svc) {
        IOObjectRelease(*slot);
        *slot = IO_OBJECT_NULL;
    }
}

static kern_return_t smc_call(io_connect_t conn, const SMCKeyData_t *in, SMCKeyData_t *out) {
    size_t out_size = sizeof(SMCKeyData_t);
    kern_return_t kr = IOConnectCallStructMethod(
        conn,
        KERNEL_INDEX_SMC,
        in,
        sizeof(SMCKeyData_t),
        out,
        &out_size
    );
    if (kr != kIOReturnSuccess) {
        if (kr == kIOReturnNotOpen || kr == kIOReturnIPCError) {
            pthread_mutex_lock(&g_cache_mu);
            if (g_conn_cache.conn == conn) {
                reset_conn_cache_locked(conn);
            }
            pthread_mutex_unlock(&g_cache_mu);
        }
        return kr;
    }
    if (out_size != sizeof(SMCKeyData_t)) {
        return kIOReturnUnderrun;
    }
    return kIOReturnSuccess;
}

static int smc_get_key_info(io_connect_t conn, const char *key, SMCKeyData_keyInfo_t *out_info, int32_t *out_kr, int32_t *out_res) {
    UInt32 key_code = str_to_key(key);

    pthread_mutex_lock(&g_cache_mu);
    if (g_conn_cache.conn == conn) {
        for (size_t i = 0; i < g_conn_cache.count; i++) {
            if (g_conn_cache.entries[i].key == key_code) {
                if (out_info) *out_info = g_conn_cache.entries[i].info;
                if (out_kr) *out_kr = 0;
                if (out_res) *out_res = 0;
                pthread_mutex_unlock(&g_cache_mu);
                return 0;
            }
        }
    }
    pthread_mutex_unlock(&g_cache_mu);

    SMCKeyData_t in = {0};
    SMCKeyData_t out = {0};
    in.key = key_code;
    in.data8 = SMC_CMD_READ_KEYINFO;

    kern_return_t kr = smc_call(conn, &in, &out);
    if (out_kr) *out_kr = (int32_t)kr;
    if (out_res) *out_res = (int32_t)(uint8_t)out.result;
    if (kr != kIOReturnSuccess || out.result != 0 || out.keyInfo.dataSize == 0) {
        return -1;
    }

    pthread_mutex_lock(&g_cache_mu);
    if (g_conn_cache.conn != conn) {
        reset_conn_cache_locked(conn);
    }
    bool exists = false;
    for (size_t i = 0; i < g_conn_cache.count; i++) {
        if (g_conn_cache.entries[i].key == key_code) {
            g_conn_cache.entries[i].info = out.keyInfo;
            exists = true;
            break;
        }
    }
    if (!exists && g_conn_cache.count < SMC_KEYINFO_CACHE_CAP) {
        g_conn_cache.entries[g_conn_cache.count].key = key_code;
        g_conn_cache.entries[g_conn_cache.count].info = out.keyInfo;
        g_conn_cache.count++;
    }
    pthread_mutex_unlock(&g_cache_mu);

    if (out_info) *out_info = out.keyInfo;
    return 0;
}

static int smc_read_key(io_connect_t conn, const char *key, uint8_t *buf, uint32_t buf_len, uint32_t *out_size, int32_t *out_kr, int32_t *out_res) {
    SMCKeyData_keyInfo_t info = {0};
    if (smc_get_key_info(conn, key, &info, out_kr, out_res) != 0) {
        return -1;
    }
    if (info.dataSize > 32 || info.dataSize > buf_len) {
        return -2;
    }

    SMCKeyData_t in = {0};
    SMCKeyData_t out = {0};
    in.key = str_to_key(key);
    in.keyInfo.dataSize = info.dataSize;
    in.data8 = SMC_CMD_READ_BYTES;

    kern_return_t kr = smc_call(conn, &in, &out);
    if (out_kr) *out_kr = (int32_t)kr;
    if (out_res) *out_res = (int32_t)(uint8_t)out.result;
    if (kr != kIOReturnSuccess || out.result != 0) {
        return -3;
    }

    memcpy(buf, out.bytes, info.dataSize);
    if (out_size) *out_size = info.dataSize;
    return 0;
}

static int smc_write_key(io_connect_t conn, const char *key, const uint8_t *data, uint32_t data_len, int32_t *out_kr, int32_t *out_res) {
    SMCKeyData_keyInfo_t info = {0};
    if (smc_get_key_info(conn, key, &info, out_kr, out_res) != 0) {
        return -1;
    }
    if (info.dataSize != data_len || data_len > 32) {
        return -2;
    }

    SMCKeyData_t in = {0};
    SMCKeyData_t out = {0};
    in.key = str_to_key(key);
    in.keyInfo.dataSize = info.dataSize;
    in.keyInfo.dataType = info.dataType;
    in.data8 = SMC_CMD_WRITE_BYTES;
    memcpy(in.bytes, data, data_len);

    kern_return_t kr = smc_call(conn, &in, &out);
    if (out_kr) *out_kr = (int32_t)kr;
    if (out_res) *out_res = (int32_t)(uint8_t)out.result;
    if (kr != kIOReturnSuccess || out.result != 0) {
        return -3;
    }
    return 0;
}

static int smc_read_inhibit_candidate(
    io_connect_t conn,
    const inhibit_candidate_t *cand,
    uint8_t buf[4],
    uint32_t *out_sz,
    int32_t *out_kr,
    int32_t *out_res
) {
    uint32_t sz = 0;
    if (smc_read_key(conn, cand->key, buf, 4, &sz, out_kr, out_res) != 0) {
        return -1;
    }
    if (sz == 1 || (cand->allow_4byte && sz == 4)) {
        if (out_sz) *out_sz = sz;
        return 0;
    }
    return -2;
}

static void smc_ensure_probed(io_connect_t conn) {
    pthread_mutex_lock(&g_cache_mu);
    if (g_conn_cache.conn != conn) {
        reset_conn_cache_locked(conn);
    }
    bool need_adapter = !g_conn_cache.adapter_probed;
    bool need_inhibit = !g_conn_cache.inhibit_probed;
    pthread_mutex_unlock(&g_cache_mu);

    if (!need_adapter && !need_inhibit) {
        return;
    }

    uint8_t adapter_mask = 0;
    int chosen_adapter = -1;
    if (need_adapter) {
        for (size_t i = 0; i < kAdapterCandidateCount; i++) {
            uint8_t val = 0;
            uint32_t sz = 0;
            if (smc_read_key(conn, kAdapterCandidates[i].key, &val, 1, &sz, NULL, NULL) == 0 && sz == 1) {
                adapter_mask |= (uint8_t)(1u << i);
                if (chosen_adapter < 0 || (val & kAdapterCandidates[i].disable_val) != 0) {
                    chosen_adapter = (int)i;
                }
            }
        }
    }

    uint8_t inhibit_mask = 0;
    int chosen_inhibit = -1;
    if (need_inhibit) {
        for (size_t i = 0; i < kInhibitCandidateCount; i++) {
            uint8_t buf[4] = {0};
            uint32_t sz = 0;
            if (smc_read_inhibit_candidate(conn, &kInhibitCandidates[i], buf, &sz, NULL, NULL) == 0) {
                inhibit_mask |= (uint8_t)(1u << i);
                if (chosen_inhibit < 0 || (buf[0] & kInhibitCandidates[i].inhibit_mask) != 0) {
                    chosen_inhibit = (int)i;
                }
            }
        }
    }

    pthread_mutex_lock(&g_cache_mu);
    if (g_conn_cache.conn == conn) {
        if (need_adapter) {
            g_conn_cache.readable_adapter_mask = adapter_mask;
            g_conn_cache.pinned_adapter_idx = chosen_adapter;
            g_conn_cache.adapter_probed = true;
        }
        if (need_inhibit) {
            g_conn_cache.readable_inhibit_mask = inhibit_mask;
            g_conn_cache.pinned_inhibit_idx = chosen_inhibit;
            g_conn_cache.inhibit_probed = true;
        }
    }
    pthread_mutex_unlock(&g_cache_mu);
}

int smc_open(smc_handle_t *out_handle) {
    if (!out_handle) return -1;
    *out_handle = 0;

    io_service_t svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"));
    if (svc == IO_OBJECT_NULL) {
        return kIOReturnNotFound;
    }

    io_connect_t conn = IO_OBJECT_NULL;
    kern_return_t kr = IOServiceOpen(svc, mach_task_self(), 0, &conn);
    IOObjectRelease(svc);
    if (kr != kIOReturnSuccess) {
        return (int)kr;
    }

    pthread_mutex_lock(&g_cache_mu);
    reset_conn_cache_locked(conn);
    pthread_mutex_unlock(&g_cache_mu);

    // Probe supported adapter & inhibit keys ONCE at open so unsupported keys never trap on every poll.
    smc_ensure_probed(conn);

    *out_handle = (smc_handle_t)conn;
    return 0;
}

void smc_close(smc_handle_t handle) {
    pthread_mutex_lock(&g_cache_mu);
    if (handle != 0 && g_conn_cache.conn == (io_connect_t)handle) {
        memset(&g_conn_cache, 0, sizeof(g_conn_cache));
        g_conn_cache.pinned_adapter_idx = -1;
        g_conn_cache.pinned_inhibit_idx = -1;
    }
    release_cached_iokit_services_locked();
    pthread_mutex_unlock(&g_cache_mu);

    if (handle != 0) {
        IOServiceClose((io_connect_t)handle);
    }
}

int smc_read_adapter_blocked(
    smc_handle_t handle,
    bool *out_blocked,
    uint8_t *out_raw_val,
    char out_key[5]
) {
    if (handle == 0) return -1;
    io_connect_t conn = (io_connect_t)handle;
    smc_ensure_probed(conn);

    pthread_mutex_lock(&g_cache_mu);
    uint8_t mask = (g_conn_cache.conn == conn) ? g_conn_cache.readable_adapter_mask : 0;
    int pinned = (g_conn_cache.conn == conn) ? g_conn_cache.pinned_adapter_idx : -1;
    pthread_mutex_unlock(&g_cache_mu);

    if (mask == 0) {
        return -1;
    }

    bool found_any = false;
    uint8_t chosen_raw = 0;
    const char *chosen_key = NULL;
    bool chosen_is_pinned = false;

    for (size_t i = 0; i < kAdapterCandidateCount; i++) {
        if ((mask & (uint8_t)(1u << i)) == 0) {
            continue;
        }
        uint8_t val = 0;
        uint32_t sz = 0;
        if (smc_read_key(conn, kAdapterCandidates[i].key, &val, 1, &sz, NULL, NULL) == 0 && sz == 1) {
            if ((val & kAdapterCandidates[i].disable_val) != 0) {
                if (out_blocked) *out_blocked = true;
                if (out_raw_val) *out_raw_val = val;
                if (out_key) memcpy(out_key, kAdapterCandidates[i].key, 5);
                return 0;
            }
            bool is_pinned = ((int)i == pinned);
            if (!found_any || (is_pinned && !chosen_is_pinned)) {
                found_any = true;
                chosen_raw = val;
                chosen_key = kAdapterCandidates[i].key;
                chosen_is_pinned = is_pinned;
            }
        }
    }

    if (found_any) {
        if (out_blocked) *out_blocked = false;
        if (out_raw_val) *out_raw_val = chosen_raw;
        if (out_key && chosen_key) memcpy(out_key, chosen_key, 5);
        return 0;
    }
    return -1;
}

int smc_write_adapter_blocked(
    smc_handle_t handle,
    bool blocked,
    char out_used_key[5],
    int32_t *out_kr,
    int32_t *out_smc_res
) {
    if (handle == 0) return -1;
    io_connect_t conn = (io_connect_t)handle;
    smc_ensure_probed(conn);

    int32_t last_kr = 0;
    int32_t last_res = 0;

    pthread_mutex_lock(&g_cache_mu);
    uint8_t mask = (g_conn_cache.conn == conn) ? g_conn_cache.readable_adapter_mask : 0;
    int pinned = (g_conn_cache.conn == conn) ? g_conn_cache.pinned_adapter_idx : -1;
    pthread_mutex_unlock(&g_cache_mu);

    if (mask == 0) {
        if (out_kr) *out_kr = (int32_t)kIOReturnNotFound;
        if (out_smc_res) *out_smc_res = 0;
        return -1;
    }

    if (blocked) {
        size_t order[kAdapterCandidateCount];
        size_t order_len = 0;
        if (pinned >= 0 && (size_t)pinned < kAdapterCandidateCount && (mask & (uint8_t)(1u << pinned)) != 0) {
            order[order_len++] = (size_t)pinned;
        }
        for (size_t i = 0; i < kAdapterCandidateCount; i++) {
            if ((int)i != pinned && (mask & (uint8_t)(1u << i)) != 0) {
                order[order_len++] = i;
            }
        }

        bool found_any = false;
        bool had_verify_mismatch = false;

        for (size_t k = 0; k < order_len; k++) {
            size_t idx = order[k];
            const adapter_candidate_t *cand = &kAdapterCandidates[idx];
            uint8_t cur = 0;
            uint32_t sz = 0;
            if (smc_read_key(conn, cand->key, &cur, 1, &sz, NULL, NULL) != 0 || sz != 1) {
                continue;
            }
            found_any = true;
            uint8_t target = (uint8_t)(cur | cand->disable_val);
            if ((cur & cand->disable_val) == 0) {
                int rc = smc_write_key(conn, cand->key, &target, 1, &last_kr, &last_res);
                if (rc != 0) {
                    continue;
                }
            }

            uint8_t verify = 0;
            if (smc_read_key(conn, cand->key, &verify, 1, &sz, &last_kr, &last_res) == 0 &&
                sz == 1 &&
                (verify & cand->disable_val) != 0) {
                pthread_mutex_lock(&g_cache_mu);
                if (g_conn_cache.conn == conn) {
                    g_conn_cache.pinned_adapter_idx = (int)idx;
                }
                pthread_mutex_unlock(&g_cache_mu);
                if (out_used_key) memcpy(out_used_key, cand->key, 5);
                if (out_kr) *out_kr = 0;
                if (out_smc_res) *out_smc_res = 0;
                return 0;
            }

            // Write succeeded but read-back failed or did not match; stop immediately as ambiguous.
            had_verify_mismatch = true;
            break;
        }

        if (out_kr) *out_kr = found_any ? last_kr : (int32_t)kIOReturnNotFound;
        if (out_smc_res) *out_smc_res = last_res;
        return had_verify_mismatch ? -4 : -1;
    } else {
        // Unblock: clear ALL probed readable candidates and verify EVERY readable candidate reads back clear.
        bool found_any = false;
        bool any_write_failed = false;
        bool had_verify_mismatch = false;
        const char *used_key = NULL;

        for (size_t i = 0; i < kAdapterCandidateCount; i++) {
            if ((mask & (uint8_t)(1u << i)) == 0) {
                continue;
            }
            const adapter_candidate_t *cand = &kAdapterCandidates[i];
            uint8_t cur = 0;
            uint32_t sz = 0;
            if (smc_read_key(conn, cand->key, &cur, 1, &sz, NULL, NULL) != 0 || sz != 1) {
                continue;
            }
            found_any = true;
            if ((cur & cand->disable_val) != 0) {
                uint8_t target = (uint8_t)(cur & (uint8_t)(~cand->disable_val));
                int rc = smc_write_key(conn, cand->key, &target, 1, &last_kr, &last_res);
                if (rc != 0) {
                    any_write_failed = true;
                } else {
                    used_key = cand->key;
                }
            } else if (!used_key || (int)i == pinned) {
                used_key = cand->key;
            }

            uint8_t verify = 0;
            if (smc_read_key(conn, cand->key, &verify, 1, &sz, &last_kr, &last_res) != 0 ||
                sz != 1 ||
                (verify & cand->disable_val) != 0) {
                had_verify_mismatch = true;
            }
        }

        if (!found_any) {
            if (out_kr) *out_kr = (int32_t)kIOReturnNotFound;
            if (out_smc_res) *out_smc_res = last_res;
            return -1;
        }
        if (had_verify_mismatch) {
            if (out_kr) *out_kr = last_kr;
            if (out_smc_res) *out_smc_res = last_res;
            return -4;
        }
        if (any_write_failed) {
            if (out_kr) *out_kr = last_kr;
            if (out_smc_res) *out_smc_res = last_res;
            return -1;
        }
        if (out_used_key && used_key) memcpy(out_used_key, used_key, 5);
        if (out_kr) *out_kr = 0;
        if (out_smc_res) *out_smc_res = 0;
        return 0;
    }
}

static bool smc_probe_charge_inhibited(
    io_connect_t conn,
    bool *out_inhibited,
    char out_key[5]
) {
    smc_ensure_probed(conn);

    pthread_mutex_lock(&g_cache_mu);
    uint8_t mask = (g_conn_cache.conn == conn) ? g_conn_cache.readable_inhibit_mask : 0;
    int pinned = (g_conn_cache.conn == conn) ? g_conn_cache.pinned_inhibit_idx : -1;
    pthread_mutex_unlock(&g_cache_mu);

    // Zero kernel traps when firmware has no supported charge-inhibit keys (e.g. macOS 26/27).
    if (mask == 0) {
        if (out_inhibited) *out_inhibited = false;
        if (out_key) out_key[0] = '\0';
        return false;
    }

    bool found_any = false;
    const char *chosen_key = NULL;
    bool chosen_is_pinned = false;

    for (size_t i = 0; i < kInhibitCandidateCount; i++) {
        if ((mask & (uint8_t)(1u << i)) == 0) {
            continue;
        }
        const inhibit_candidate_t *cand = &kInhibitCandidates[i];
        uint8_t buf[4] = {0};
        uint32_t sz = 0;
        if (smc_read_inhibit_candidate(conn, cand, buf, &sz, NULL, NULL) == 0) {
            if ((buf[0] & cand->inhibit_mask) != 0) {
                if (out_inhibited) *out_inhibited = true;
                if (out_key) memcpy(out_key, cand->key, 5);
                return true;
            }
            bool is_pinned = ((int)i == pinned);
            if (!found_any || (is_pinned && !chosen_is_pinned)) {
                found_any = true;
                chosen_key = cand->key;
                chosen_is_pinned = is_pinned;
            }
        }
    }

    if (found_any) {
        if (out_inhibited) *out_inhibited = false;
        if (out_key && chosen_key) memcpy(out_key, chosen_key, 5);
        return true;
    }
    if (out_inhibited) *out_inhibited = false;
    if (out_key) out_key[0] = '\0';
    return false;
}

int smc_write_charge_inhibited(
    smc_handle_t handle,
    bool inhibited,
    char out_used_key[5],
    int32_t *out_kr,
    int32_t *out_smc_res
) {
    if (handle == 0) return -1;
    io_connect_t conn = (io_connect_t)handle;
    smc_ensure_probed(conn);

    int32_t last_kr = 0;
    int32_t last_res = 0;

    pthread_mutex_lock(&g_cache_mu);
    uint8_t mask = (g_conn_cache.conn == conn) ? g_conn_cache.readable_inhibit_mask : 0;
    int pinned = (g_conn_cache.conn == conn) ? g_conn_cache.pinned_inhibit_idx : -1;
    pthread_mutex_unlock(&g_cache_mu);

    if (mask == 0) {
        if (out_kr) *out_kr = (int32_t)kIOReturnNotFound;
        if (out_smc_res) *out_smc_res = 0;
        return -1;
    }

    if (inhibited) {
        size_t order[kInhibitCandidateCount];
        size_t order_len = 0;
        if (pinned >= 0 && (size_t)pinned < kInhibitCandidateCount && (mask & (uint8_t)(1u << pinned)) != 0) {
            order[order_len++] = (size_t)pinned;
        }
        for (size_t i = 0; i < kInhibitCandidateCount; i++) {
            if ((int)i != pinned && (mask & (uint8_t)(1u << i)) != 0) {
                order[order_len++] = i;
            }
        }

        bool found_any = false;
        bool had_verify_mismatch = false;

        for (size_t k = 0; k < order_len; k++) {
            size_t idx = order[k];
            const inhibit_candidate_t *cand = &kInhibitCandidates[idx];
            uint8_t cur[4] = {0};
            uint32_t sz = 0;
            if (smc_read_inhibit_candidate(conn, cand, cur, &sz, NULL, NULL) != 0) {
                continue;
            }
            found_any = true;
            uint8_t target[4] = {0};
            memcpy(target, cur, sz);
            target[0] = (uint8_t)(cur[0] | cand->inhibit_mask);
            if ((cur[0] & cand->inhibit_mask) == 0) {
                int rc = smc_write_key(conn, cand->key, target, sz, &last_kr, &last_res);
                if (rc != 0) {
                    continue;
                }
            }

            uint8_t verify[4] = {0};
            uint32_t vsz = 0;
            if (smc_read_inhibit_candidate(conn, cand, verify, &vsz, &last_kr, &last_res) == 0 &&
                vsz == sz &&
                (verify[0] & cand->inhibit_mask) != 0) {
                pthread_mutex_lock(&g_cache_mu);
                if (g_conn_cache.conn == conn) {
                    g_conn_cache.pinned_inhibit_idx = (int)idx;
                }
                pthread_mutex_unlock(&g_cache_mu);
                if (out_used_key) memcpy(out_used_key, cand->key, 5);
                if (out_kr) *out_kr = 0;
                if (out_smc_res) *out_smc_res = 0;
                return 0;
            }

            had_verify_mismatch = true;
            break;
        }

        if (out_kr) *out_kr = found_any ? last_kr : (int32_t)kIOReturnNotFound;
        if (out_smc_res) *out_smc_res = last_res;
        return had_verify_mismatch ? -4 : -1;
    } else {
        bool found_any = false;
        bool any_write_failed = false;
        bool had_verify_mismatch = false;
        const char *used_key = NULL;

        for (size_t i = 0; i < kInhibitCandidateCount; i++) {
            if ((mask & (uint8_t)(1u << i)) == 0) {
                continue;
            }
            const inhibit_candidate_t *cand = &kInhibitCandidates[i];
            uint8_t cur[4] = {0};
            uint32_t sz = 0;
            if (smc_read_inhibit_candidate(conn, cand, cur, &sz, NULL, NULL) != 0) {
                continue;
            }
            found_any = true;
            if ((cur[0] & cand->inhibit_mask) != 0) {
                uint8_t target[4] = {0};
                memcpy(target, cur, sz);
                target[0] = (uint8_t)(cur[0] & (uint8_t)(~cand->inhibit_mask));
                int rc = smc_write_key(conn, cand->key, target, sz, &last_kr, &last_res);
                if (rc != 0) {
                    any_write_failed = true;
                } else {
                    used_key = cand->key;
                }
            } else if (!used_key || (int)i == pinned) {
                used_key = cand->key;
            }

            uint8_t verify[4] = {0};
            uint32_t vsz = 0;
            if (smc_read_inhibit_candidate(conn, cand, verify, &vsz, &last_kr, &last_res) != 0 ||
                vsz != sz ||
                (verify[0] & cand->inhibit_mask) != 0) {
                had_verify_mismatch = true;
            }
        }

        if (!found_any) {
            if (out_kr) *out_kr = (int32_t)kIOReturnNotFound;
            if (out_smc_res) *out_smc_res = last_res;
            return -1;
        }
        if (had_verify_mismatch) {
            if (out_kr) *out_kr = last_kr;
            if (out_smc_res) *out_smc_res = last_res;
            return -4;
        }
        if (any_write_failed) {
            if (out_kr) *out_kr = last_kr;
            if (out_smc_res) *out_smc_res = last_res;
            return -1;
        }
        if (out_used_key && used_key) memcpy(out_used_key, used_key, 5);
        if (out_kr) *out_kr = 0;
        if (out_smc_res) *out_smc_res = 0;
        return 0;
    }
}

static bool cf_dict_get_int64(CFDictionaryRef dict, CFStringRef key, int64_t *out_val) {
    if (!dict) return false;
    CFTypeRef val = CFDictionaryGetValue(dict, key);
    if (!val || CFGetTypeID(val) != CFNumberGetTypeID()) return false;
    return CFNumberGetValue((CFNumberRef)val, kCFNumberSInt64Type, out_val);
}

static bool cf_dict_get_positive_int32(CFDictionaryRef dict, CFStringRef key, int32_t *out_val) {
    int64_t v = 0;
    if (!cf_dict_get_int64(dict, key, &v) || v <= 0 || v > INT32_MAX) {
        return false;
    }
    *out_val = (int32_t)v;
    return true;
}

static bool cf_dict_get_bool(CFDictionaryRef dict, CFStringRef key, bool *out_val) {
    if (!dict) return false;
    CFTypeRef val = CFDictionaryGetValue(dict, key);
    if (!val) return false;
    if (CFGetTypeID(val) == CFBooleanGetTypeID()) {
        *out_val = CFBooleanGetValue((CFBooleanRef)val);
        return true;
    }
    if (CFGetTypeID(val) == CFNumberGetTypeID()) {
        int64_t n = 0;
        if (CFNumberGetValue((CFNumberRef)val, kCFNumberSInt64Type, &n)) {
            *out_val = (n != 0);
            return true;
        }
    }
    return false;
}

static bool cf_dict_get_cstr(CFDictionaryRef dict, CFStringRef key, char *buf, size_t buf_len) {
    if (!dict || !buf || buf_len == 0) return false;
    CFTypeRef val = CFDictionaryGetValue(dict, key);
    if (!val || CFGetTypeID(val) != CFStringGetTypeID()) return false;
    return CFStringGetCString((CFStringRef)val, buf, (CFIndex)buf_len, kCFStringEncodingUTF8);
}

static void read_usb_pd_sop_info_cached(bool plugged, int32_t target_port, int32_t *out_pd_rev, bool *out_is_magsafe3) {
    if (out_pd_rev) *out_pd_rev = 0;
    if (out_is_magsafe3) *out_is_magsafe3 = false;

    if (!plugged) {
        pthread_mutex_lock(&g_cache_mu);
        g_pd_cache.valid = false;
        pthread_mutex_unlock(&g_cache_mu);
        return;
    }

    pthread_mutex_lock(&g_cache_mu);
    if (g_pd_cache.valid && g_pd_cache.plugged == plugged && g_pd_cache.ac_port == target_port) {
        if (out_pd_rev) *out_pd_rev = g_pd_cache.pd_rev;
        if (out_is_magsafe3) *out_is_magsafe3 = g_pd_cache.is_magsafe3;
        pthread_mutex_unlock(&g_cache_mu);
        return;
    }
    pthread_mutex_unlock(&g_cache_mu);

    io_iterator_t iter = IO_OBJECT_NULL;
    if (IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOPortTransportComponentCCUSBPDSOP"), &iter) != kIOReturnSuccess) {
        return;
    }

    int32_t resolved_rev = 0;
    bool resolved_ms3 = false;
    int32_t single_rev = 0;
    bool single_ms3 = false;
    int sop_count = 0;
    bool matched_exact = false;

    io_service_t svc = IO_OBJECT_NULL;
    while ((svc = IOIteratorNext(iter)) != IO_OBJECT_NULL) {
        CFMutableDictionaryRef props = NULL;
        if (IORegistryEntryCreateCFProperties(svc, &props, kCFAllocatorDefault, 0) == kIOReturnSuccess && props) {
            int64_t rev = 0;
            int64_t pnum = -1;
            char ptype[32] = {0};
            bool has_rev = cf_dict_get_int64(props, CFSTR("Specification Revision"), &rev);
            cf_dict_get_int64(props, CFSTR("ParentBuiltInPortNumber"), &pnum);
            cf_dict_get_cstr(props, CFSTR("ParentBuiltInPortTypeDescription"), ptype, sizeof(ptype));
            bool is_ms3 = (strstr(ptype, "MagSafe") != NULL);

            if (has_rev && rev > 0) {
                sop_count++;
                if (sop_count == 1) {
                    single_rev = (int32_t)rev;
                    single_ms3 = is_ms3;
                }
                if (target_port >= 0 && pnum == target_port) {
                    resolved_rev = (int32_t)rev;
                    resolved_ms3 = is_ms3;
                    matched_exact = true;
                }
            }
            CFRelease(props);
        }
        IOObjectRelease(svc);
        if (matched_exact) break;
    }
    IOObjectRelease(iter);

    // Never borrow another port's SOP when target_port >= 0 mismatches.
    // Only fallback when target_port < 0 and a single SOP exists.
    if (!matched_exact && target_port < 0 && sop_count == 1 && single_rev > 0) {
        resolved_rev = single_rev;
        resolved_ms3 = single_ms3;
    }

    pthread_mutex_lock(&g_cache_mu);
    g_pd_cache.valid = true;
    g_pd_cache.plugged = plugged;
    g_pd_cache.ac_port = target_port;
    g_pd_cache.pd_rev = resolved_rev;
    g_pd_cache.is_magsafe3 = resolved_ms3;
    pthread_mutex_unlock(&g_cache_mu);

    if (out_pd_rev) *out_pd_rev = resolved_rev;
    if (out_is_magsafe3) *out_is_magsafe3 = resolved_ms3;
}

static bool port_controller_entry_has_active_epr(CFDictionaryRef dict) {
    int64_t nepr = 0;
    if (!cf_dict_get_int64(dict, CFSTR("PortControllerNEprPDOs"), &nepr) || nepr <= 0) {
        return false;
    }
    int64_t loser = 0;
    if (cf_dict_get_int64(dict, CFSTR("PortControllerLoserReason"), &loser) && loser != 0) {
        return false;
    }
    int64_t max_pwr = 0;
    if (cf_dict_get_int64(dict, CFSTR("PortControllerMaxPower"), &max_pwr) && max_pwr <= 0) {
        return false;
    }
    return true;
}

static float read_smc_float_le(io_connect_t conn, const char *key, bool *ok) {
    uint8_t b[4] = {0};
    uint32_t sz = 0;
    if (smc_read_key(conn, key, b, 4, &sz, NULL, NULL) == 0 && sz == 4) {
        float f = 0.0f;
        memcpy(&f, b, 4);
        if (isfinite(f)) {
            if (ok) *ok = true;
            return f;
        }
    }
    if (ok) *ok = false;
    return 0.0f;
}

static bool read_pack_battery_temp_c(double *out_temp_c, bool *out_pf_fault) {
    if (out_pf_fault) *out_pf_fault = false;

    pthread_mutex_lock(&g_cache_mu);
    io_service_t pack = get_cached_service_locked(&g_batt_pack_svc, "AppleSmartBatteryPack");
    pthread_mutex_unlock(&g_cache_mu);

    if (pack == IO_OBJECT_NULL) {
        return false;
    }

    CFTypeRef bdata_ref = IORegistryEntryCreateCFProperty(pack, CFSTR("BatteryData"), kCFAllocatorDefault, 0);
    if (!bdata_ref) {
        pthread_mutex_lock(&g_cache_mu);
        invalidate_cached_service_locked(&g_batt_pack_svc, pack);
        io_service_t retry_pack = get_cached_service_locked(&g_batt_pack_svc, "AppleSmartBatteryPack");
        pthread_mutex_unlock(&g_cache_mu);
        IOObjectRelease(pack);
        if (retry_pack == IO_OBJECT_NULL) {
            return false;
        }
        pack = retry_pack;
        bdata_ref = IORegistryEntryCreateCFProperty(pack, CFSTR("BatteryData"), kCFAllocatorDefault, 0);
    }

    bool found = false;
    if (bdata_ref && CFGetTypeID(bdata_ref) == CFDictionaryGetTypeID()) {
        CFDictionaryRef bdata = (CFDictionaryRef)bdata_ref;
        int64_t pf_fail = 0;
        if (cf_dict_get_int64(bdata, CFSTR("BatteryPfCommsFailure"), &pf_fail) && pf_fail != 0) {
            if (out_pf_fault) *out_pf_fault = true;
        }
        // AppleSmartBatteryPack.BatteryData.{Temperature, VirtualTemperature} are 0.01 °C on Apple Silicon.
        int64_t raw_centi_c = 0;
        if (cf_dict_get_int64(bdata, CFSTR("Temperature"), &raw_centi_c) ||
            cf_dict_get_int64(bdata, CFSTR("VirtualTemperature"), &raw_centi_c)) {
            if (out_temp_c) *out_temp_c = (double)raw_centi_c / 100.0;
            found = true;
        }
    }

    if (bdata_ref) CFRelease(bdata_ref);
    IOObjectRelease(pack);
    return found;
}

static bool read_clamshell_closed_cached(void) {
    pthread_mutex_lock(&g_cache_mu);
    io_service_t root = get_cached_service_locked(&g_pm_root_svc, "IOPMrootDomain");
    pthread_mutex_unlock(&g_cache_mu);

    if (root == IO_OBJECT_NULL) {
        return false;
    }

    CFTypeRef prop = IORegistryEntryCreateCFProperty(root, CFSTR("AppleClamshellState"), kCFAllocatorDefault, 0);
    IOObjectRelease(root);
    if (!prop) {
        return false;
    }

    bool closed = false;
    if (CFGetTypeID(prop) == CFBooleanGetTypeID()) {
        closed = CFBooleanGetValue((CFBooleanRef)prop);
    } else if (CFGetTypeID(prop) == CFNumberGetTypeID()) {
        int32_t v = 0;
        if (CFNumberGetValue((CFNumberRef)prop, kCFNumberSInt32Type, &v)) {
            closed = (v != 0);
        }
    }
    CFRelease(prop);
    return closed;
}

int smc_read_telemetry(smc_handle_t handle, smc_telemetry_t *out) {
    if (!out) return -1;
    memset(out, 0, sizeof(*out));
    out->battery_percent = -1;
    out->ac_port = -1;
    out->time_remaining_minutes = -1;
    out->cycle_count = -1;
    out->clamshell_closed = read_clamshell_closed_cached();

    bool has_smc_batt_power = false;
    bool has_batt_power = false;
    bool has_smc_adapter_power = false;
    bool has_adapter_power = false;
    bool has_smc_pstr = false;
    double smc_pstr_watts = 0.0;
    bool has_telem_sys_load = false;
    double telem_sys_load_watts = 0.0;

    bool has_buic = false;
    uint8_t buic_val = 0;

    if (handle != 0) {
        out->smc_available = true;
        io_connect_t conn = (io_connect_t)handle;

        bool blocked = false;
        uint8_t raw = 0;
        char key[5] = {0};
        if (smc_read_adapter_blocked(handle, &blocked, &raw, key) == 0) {
            out->adapter_control_available = true;
            out->adapter_blocked = blocked;
            out->adapter_raw_byte = raw;
            memcpy(out->adapter_key, key, 5);
        }

        bool inhibited = false;
        char inh_key[5] = {0};
        if (smc_probe_charge_inhibited(conn, &inhibited, inh_key)) {
            out->charge_inhibit_available = true;
            out->charge_inhibited = inhibited;
            memcpy(out->charge_inhibit_key, inh_key, 5);
        }

        uint8_t acw = 0;
        uint32_t sz = 0;
        if (smc_read_key(conn, "AC-W", &acw, 1, &sz, NULL, NULL) == 0 && sz == 1) {
            out->ac_port = (int32_t)(int8_t)acw;
        }

        uint8_t acfp = 0;
        if (smc_read_key(conn, "ACFP", &acfp, 1, &sz, NULL, NULL) == 0 && sz == 1) {
            out->ac_present_flag = (acfp != 0);
        }

        uint8_t buic = 0;
        if (smc_read_key(conn, "BUIC", &buic, 1, &sz, NULL, NULL) == 0 && sz == 1 && buic <= 100) {
            has_buic = true;
            buic_val = buic;
        }

        uint8_t b0ac[2] = {0};
        uint8_t b0av[2] = {0};
        if (smc_read_key(conn, "B0AC", b0ac, 2, &sz, NULL, NULL) == 0 && sz == 2) {
            int16_t ma = (int16_t)((uint16_t)b0ac[0] | ((uint16_t)b0ac[1] << 8));
            out->battery_amperage_ma = (int32_t)ma;
            if (smc_read_key(conn, "B0AV", b0av, 2, &sz, NULL, NULL) == 0 && sz == 2) {
                uint16_t mv = (uint16_t)((uint16_t)b0av[0] | ((uint16_t)b0av[1] << 8));
                out->battery_voltage_mv = (int32_t)mv;
                if (mv > 0) {
                    out->battery_watts = ((double)mv * (double)ma) / 1000000.0;
                    has_smc_batt_power = true;
                    has_batt_power = true;
                }
            }
        }

        bool ok_pdtr = false;
        float pdtr = read_smc_float_le(conn, "PDTR", &ok_pdtr);
        if (ok_pdtr && pdtr >= 0.0f && pdtr < 500.0f) {
            out->adapter_watts = (double)pdtr;
            has_smc_adapter_power = true;
            has_adapter_power = true;
        }

        bool ok_pstr = false;
        float pstr = read_smc_float_le(conn, "PSTR", &ok_pstr);
        if (ok_pstr && pstr >= 0.0f && pstr < 500.0f) {
            smc_pstr_watts = (double)pstr;
            has_smc_pstr = true;
        }
    }

    bool has_batt_props = false;
    bool has_iokit_pct = false;
    int32_t iokit_pct = -1;
    bool has_batt_node_temp = false;
    double batt_node_temp_c = 0.0;

    pthread_mutex_lock(&g_cache_mu);
    io_service_t batt = get_cached_service_locked(&g_batt_svc, "AppleSmartBattery");
    pthread_mutex_unlock(&g_cache_mu);

    if (batt != IO_OBJECT_NULL) {
        CFMutableDictionaryRef props = NULL;
        if (IORegistryEntryCreateCFProperties(batt, &props, kCFAllocatorDefault, 0) != kIOReturnSuccess || !props) {
            pthread_mutex_lock(&g_cache_mu);
            invalidate_cached_service_locked(&g_batt_svc, batt);
            io_service_t retry_batt = get_cached_service_locked(&g_batt_svc, "AppleSmartBattery");
            pthread_mutex_unlock(&g_cache_mu);
            IOObjectRelease(batt);
            batt = retry_batt;
            if (batt != IO_OBJECT_NULL) {
                (void)IORegistryEntryCreateCFProperties(batt, &props, kCFAllocatorDefault, 0);
            }
        }

        if (props) {
            has_batt_props = true;

            int64_t cur_cap = 0, max_cap = 0;
            if (cf_dict_get_int64(props, CFSTR("CurrentCapacity"), &cur_cap) && cur_cap >= 0 &&
                cf_dict_get_int64(props, CFSTR("MaxCapacity"), &max_cap) && max_cap > 0) {
                int32_t pct = (max_cap == 100)
                    ? (int32_t)cur_cap
                    : (int32_t)((cur_cap * 100 + max_cap / 2) / max_cap);
                if (pct >= 0 && pct <= 100) {
                    has_iokit_pct = true;
                    iokit_pct = pct;
                }
            }

            // Battery health capacities: read mAh from BatteryData dict (top-level MaxCapacity is %).
            int64_t cycle_cnt = -1;
            if (cf_dict_get_int64(props, CFSTR("CycleCount"), &cycle_cnt) && cycle_cnt >= 0) {
                out->cycle_count = (int32_t)cycle_cnt;
            }
            CFTypeRef bdata_ref = CFDictionaryGetValue(props, CFSTR("BatteryData"));
            CFDictionaryRef bdata_dict = (bdata_ref && CFGetTypeID(bdata_ref) == CFDictionaryGetTypeID())
                ? (CFDictionaryRef)bdata_ref
                : NULL;
            int32_t cap_val = 0;
            if (cf_dict_get_positive_int32(bdata_dict, CFSTR("DesignCapacity"), &cap_val) ||
                cf_dict_get_positive_int32(props, CFSTR("DesignCapacity"), &cap_val)) {
                out->design_capacity_mah = cap_val;
            }
            if (cf_dict_get_positive_int32(bdata_dict, CFSTR("NominalChargeCapacity"), &cap_val) ||
                cf_dict_get_positive_int32(props, CFSTR("NominalChargeCapacity"), &cap_val)) {
                out->nominal_capacity_mah = cap_val;
            }
            if (cf_dict_get_positive_int32(bdata_dict, CFSTR("AppleRawMaxCapacity"), &cap_val) ||
                cf_dict_get_positive_int32(bdata_dict, CFSTR("FullChargeCapacity"), &cap_val) ||
                cf_dict_get_positive_int32(props, CFSTR("AppleRawMaxCapacity"), &cap_val) ||
                cf_dict_get_positive_int32(props, CFSTR("FullChargeCapacity"), &cap_val)) {
                out->raw_max_capacity_mah = cap_val;
            }

            // Fallback AppleSmartBattery Temperature (0.01 °C on Apple Silicon) used ONLY if AppleSmartBatteryPack lacks it.
            int64_t raw_parent_temp = 0;
            if (cf_dict_get_int64(props, CFSTR("Temperature"), &raw_parent_temp)) {
                batt_node_temp_c = (double)raw_parent_temp / 100.0;
                has_batt_node_temp = true;
            }

            bool ext = false, raw_ext = false, chg = false;
            if (cf_dict_get_bool(props, CFSTR("ExternalConnected"), &ext)) {
                out->external_connected = ext;
            }
            if (cf_dict_get_bool(props, CFSTR("AppleRawExternalConnected"), &raw_ext)) {
                out->raw_external_connected = raw_ext;
            }
            if (cf_dict_get_bool(props, CFSTR("IsCharging"), &chg)) {
                out->is_charging = chg;
            }

            if (!has_smc_batt_power) {
                int64_t mv = 0, ma = 0;
                if (cf_dict_get_int64(props, CFSTR("Voltage"), &mv) && mv > 0) {
                    out->battery_voltage_mv = (int32_t)mv;
                }
                if (cf_dict_get_int64(props, CFSTR("InstantAmperage"), &ma)) {
                    out->battery_amperage_ma = (int32_t)ma;
                } else if (cf_dict_get_int64(props, CFSTR("Amperage"), &ma)) {
                    out->battery_amperage_ma = (int32_t)ma;
                }
                if (out->battery_voltage_mv > 0) {
                    out->battery_watts = ((double)out->battery_voltage_mv * (double)out->battery_amperage_ma) / 1000000.0;
                    has_batt_power = true;
                }
            }

            int64_t ipd_power_mw = 0, ipd_volt_mv = 0, ipd_curr_ma = 0;
            CFTypeRef dist_ref = CFDictionaryGetValue(props, CFSTR("PowerDistribution"));
            if (dist_ref && CFGetTypeID(dist_ref) == CFDictionaryGetTypeID()) {
                CFDictionaryRef dist = (CFDictionaryRef)dist_ref;
                cf_dict_get_int64(dist, CFSTR("IPDInputPower"), &ipd_power_mw);
                cf_dict_get_int64(dist, CFSTR("IPDInputVoltage"), &ipd_volt_mv);
                cf_dict_get_int64(dist, CFSTR("IPDInputCurrent"), &ipd_curr_ma);
            }

            int64_t family_code_raw = 0;
            bool has_family_code = false;
            bool is_wireless = false;
            char adapter_desc[64] = {0};

            CFTypeRef adapter_ref = CFDictionaryGetValue(props, CFSTR("AdapterDetails"));
            if (adapter_ref && CFGetTypeID(adapter_ref) == CFDictionaryGetTypeID()) {
                CFDictionaryRef ad = (CFDictionaryRef)adapter_ref;
                int64_t watts = 0, volt = 0, curr = 0;
                if (cf_dict_get_int64(ad, CFSTR("Watts"), &watts) && watts > 0) {
                    out->adapter_rated_watts = (int32_t)watts;
                }
                if (cf_dict_get_int64(ad, CFSTR("AdapterVoltage"), &volt) && volt > 0) {
                    out->adapter_voltage_mv = (int32_t)volt;
                }
                if (cf_dict_get_int64(ad, CFSTR("Current"), &curr) && curr > 0) {
                    out->adapter_current_ma = (int32_t)curr;
                }
                if (cf_dict_get_int64(ad, CFSTR("FamilyCode"), &family_code_raw)) {
                    has_family_code = true;
                }
                cf_dict_get_bool(ad, CFSTR("IsWireless"), &is_wireless);
                cf_dict_get_cstr(ad, CFSTR("Description"), adapter_desc, sizeof(adapter_desc));
            }
            if (out->adapter_voltage_mv == 0 && ipd_volt_mv > 0) {
                out->adapter_voltage_mv = (int32_t)ipd_volt_mv;
            }
            if (out->adapter_current_ma == 0 && ipd_curr_ma > 0) {
                out->adapter_current_ma = (int32_t)ipd_curr_ma;
            }
            if (out->adapter_rated_watts == 0 && ipd_power_mw >= 1000) {
                out->adapter_rated_watts = (int32_t)(ipd_power_mw / 1000);
            }
            if (out->adapter_rated_watts == 0 && out->adapter_voltage_mv > 0 && out->adapter_current_ma > 0) {
                out->adapter_rated_watts = (int32_t)llround(((double)out->adapter_voltage_mv * (double)out->adapter_current_ma) / 1000000.0);
            }

            // Only inspect matched active port for EPR PDOs; never scan arbitrary inactive ports.
            bool active_port_has_epr = false;
            CFTypeRef pc_ref = CFDictionaryGetValue(props, CFSTR("PortControllerInfo"));
            if (pc_ref && CFGetTypeID(pc_ref) == CFArrayGetTypeID() && out->ac_port >= 0) {
                CFArrayRef arr = (CFArrayRef)pc_ref;
                CFIndex cnt = CFArrayGetCount(arr);
                CFIndex target_idx = (out->ac_port >= 1) ? (CFIndex)(out->ac_port - 1) : 0;
                if (target_idx >= 0 && target_idx < cnt) {
                    CFTypeRef item = CFArrayGetValueAtIndex(arr, target_idx);
                    if (item && CFGetTypeID(item) == CFDictionaryGetTypeID()) {
                        active_port_has_epr = port_controller_entry_has_active_epr((CFDictionaryRef)item);
                    }
                }
            }

            CFTypeRef telem_ref = CFDictionaryGetValue(props, CFSTR("PowerTelemetryData"));
            if (telem_ref && CFGetTypeID(telem_ref) == CFDictionaryGetTypeID()) {
                CFDictionaryRef telem = (CFDictionaryRef)telem_ref;
                int64_t power_in_mw = 0, sys_load_mw = 0;
                if (!has_smc_adapter_power && cf_dict_get_int64(telem, CFSTR("SystemPowerIn"), &power_in_mw) && power_in_mw >= 0) {
                    out->adapter_watts = (double)power_in_mw / 1000.0;
                    has_adapter_power = true;
                }
                if (cf_dict_get_int64(telem, CFSTR("SystemLoad"), &sys_load_mw) && sys_load_mw >= 0) {
                    telem_sys_load_watts = (double)sys_load_mw / 1000.0;
                    has_telem_sys_load = true;
                }
            }

            // Do not treat stale AdapterDetails alone as plugged in.
            out->physically_plugged_in =
                out->external_connected ||
                out->raw_external_connected ||
                out->ac_present_flag ||
                (out->ac_port > 0) ||
                (ipd_power_mw > 0);

            // Reconcile is_charging immediately with live SMC power & control state because
            // IORegistry AppleSmartBattery.IsCharging lags 10-20s across AC block/restore edges.
            if (out->adapter_blocked || out->charge_inhibited || !out->physically_plugged_in ||
                (has_batt_power && out->battery_watts < -0.5)) {
                out->is_charging = false;
            } else if (out->physically_plugged_in && !out->adapter_blocked && !out->charge_inhibited &&
                       has_batt_power && out->battery_watts > 0.5) {
                out->is_charging = true;
            }

            // Gate time_remaining_minutes by reconciled charging direction so stale AvgTimeToEmpty
            // is never surfaced while charging (or AvgTimeToFull while discharging).
            if (out->is_charging) {
                int64_t t_full = -1;
                if (cf_dict_get_int64(props, CFSTR("AvgTimeToFull"), &t_full) && t_full >= 0 && t_full < 65535) {
                    out->time_remaining_minutes = (int32_t)t_full;
                } else {
                    out->time_remaining_minutes = -1;
                }
            } else if (has_batt_power && out->battery_watts < -0.2) {
                int64_t t_empty = -1;
                if (cf_dict_get_int64(props, CFSTR("AvgTimeToEmpty"), &t_empty) && t_empty >= 0 && t_empty < 65535) {
                    out->time_remaining_minutes = (int32_t)t_empty;
                } else {
                    out->time_remaining_minutes = -1;
                }
            } else {
                out->time_remaining_minutes = -1;
            }

            if (out->physically_plugged_in) {
                uint32_t fc = (uint32_t)family_code_raw;
                int32_t pd_rev = 0;
                bool is_ms3 = false;
                read_usb_pd_sop_info_cached(true, out->ac_port, &pd_rev, &is_ms3);

                if (is_wireless) {
                    snprintf(out->adapter_protocol, sizeof(out->adapter_protocol), "Wireless");
                } else if (pd_rev > 0 || (has_family_code && fc == 0xE000400Au) || strstr(adapter_desc, "pd") != NULL || strstr(adapter_desc, "PD") != NULL) {
                    const char *prefix = is_ms3 ? "MagSafe 3" : "USB-C";
                    bool is_epr = (out->adapter_voltage_mv > 21500) ||
                                  (active_port_has_epr && out->adapter_voltage_mv > 20500);
                    if (is_epr) {
                        snprintf(out->adapter_protocol, sizeof(out->adapter_protocol), "%s PD 3.1 EPR", prefix);
                    } else if (pd_rev == 3) {
                        snprintf(out->adapter_protocol, sizeof(out->adapter_protocol), "%s PD 3.0", prefix);
                    } else if (pd_rev == 2) {
                        snprintf(out->adapter_protocol, sizeof(out->adapter_protocol), "%s PD 2.0", prefix);
                    } else if (pd_rev == 1) {
                        snprintf(out->adapter_protocol, sizeof(out->adapter_protocol), "%s PD 1.0", prefix);
                    } else {
                        snprintf(out->adapter_protocol, sizeof(out->adapter_protocol), "%s PD", prefix);
                    }
                } else if (has_family_code && (fc == 0xE0004008u || fc == 0xE0004009u)) {
                    snprintf(out->adapter_protocol, sizeof(out->adapter_protocol), "USB-C");
                } else if (has_family_code && (fc >= 0xE0004000u && fc <= 0xE0004007u)) {
                    snprintf(out->adapter_protocol, sizeof(out->adapter_protocol), "USB");
                } else if (has_family_code && (fc == 0xE000400Bu || (fc >= 0xE0000000u && fc <= 0xE00000FFu))) {
                    snprintf(out->adapter_protocol, sizeof(out->adapter_protocol), "MagSafe / AC");
                } else if (adapter_desc[0] != '\0') {
                    snprintf(out->adapter_protocol, sizeof(out->adapter_protocol), "%s", adapter_desc);
                } else {
                    snprintf(out->adapter_protocol, sizeof(out->adapter_protocol), "AC");
                }
            } else {
                read_usb_pd_sop_info_cached(false, -1, NULL, NULL);
                out->adapter_rated_watts = 0;
                out->adapter_voltage_mv = 0;
                out->adapter_current_ma = 0;
                out->adapter_protocol[0] = '\0';
            }

            CFRelease(props);
        }
        if (batt != IO_OBJECT_NULL) {
            IOObjectRelease(batt);
        }
    }

    // Cross-check BUIC (uint8_t) against AppleSmartBattery CurrentCapacity:
    // - If BUIC == 0 while CurrentCapacity > 5 (or |BUIC - CurrentCapacity| > 15), trust CurrentCapacity.
    // - If CurrentCapacity is unreadable (e.g. desktop Mac or IOKit failure), never trust BUIC == 0; return -1 if no battery node exists.
    if (has_buic && has_iokit_pct) {
        int diff = abs((int)buic_val - (int)iokit_pct);
        if ((buic_val == 0 && iokit_pct > 5) || diff > 15) {
            out->battery_percent = iokit_pct;
        } else {
            out->battery_percent = (int32_t)buic_val;
        }
    } else if (has_iokit_pct) {
        out->battery_percent = iokit_pct;
    } else if (has_buic && has_batt_props && buic_val > 0) {
        out->battery_percent = (int32_t)buic_val;
    } else {
        out->battery_percent = -1;
    }

    // Battery temperature resolution (never guess units by magnitude):
    // 1. AppleSmartBatteryPack.BatteryData.{Temperature, VirtualTemperature} (0.01 °C)
    // 2. Fallback ONLY if missing: AppleSmartBattery.Temperature (0.01 °C)
    // 3. Fallback ONLY if missing: SMC TB0T (little-endian IEEE-754 float °C)
    double raw_temp_c = 0.0;
    bool has_raw_temp = false;
    bool pf_fault = false;

    if (read_pack_battery_temp_c(&raw_temp_c, &pf_fault)) {
        has_raw_temp = true;
    } else if (has_batt_node_temp) {
        raw_temp_c = batt_node_temp_c;
        has_raw_temp = true;
    } else if (handle != 0) {
        bool ok_tb0t = false;
        float tb0t = read_smc_float_le((io_connect_t)handle, "TB0T", &ok_tb0t);
        if (ok_tb0t) {
            raw_temp_c = (double)tb0t;
            has_raw_temp = true;
        }
    }

    if (has_raw_temp) {
        if (!pf_fault && isfinite(raw_temp_c) && raw_temp_c >= 10.0 && raw_temp_c <= 85.0) {
            out->battery_temp_c = raw_temp_c;
            out->battery_temp_valid = true;
            out->battery_temp_fault = false;
        } else {
            out->battery_temp_c = isfinite(raw_temp_c) ? raw_temp_c : 0.0;
            out->battery_temp_valid = false;
            out->battery_temp_fault = true;
        }
    } else {
        out->battery_temp_c = 0.0;
        out->battery_temp_valid = false;
        out->battery_temp_fault = pf_fault;
    }

    if (!has_batt_props) {
        out->physically_plugged_in = out->ac_present_flag || (out->ac_port > 0);
        if (!out->physically_plugged_in) {
            read_usb_pd_sop_info_cached(false, -1, NULL, NULL);
        }
    }

    // Compute system_load_watts AFTER PowerTelemetryData fallback fills adapter_watts.
    if (has_batt_power && (has_adapter_power || !out->physically_plugged_in || out->adapter_blocked)) {
        double load = out->adapter_watts - out->battery_watts;
        out->system_load_watts = load > 0.0 ? load : 0.0;
    } else if (has_smc_pstr) {
        out->system_load_watts = smc_pstr_watts;
    } else if (has_telem_sys_load) {
        out->system_load_watts = telem_sys_load_watts;
    } else if (has_batt_power) {
        double load = out->adapter_watts - out->battery_watts;
        out->system_load_watts = load > 0.0 ? load : 0.0;
    }

    if (fabs(out->adapter_watts) < 0.05) out->adapter_watts = 0.0;
    if (fabs(out->battery_watts) < 0.05) out->battery_watts = 0.0;

    return 0;
}

int smc_get_sleep_disabled(void) {
    pthread_mutex_lock(&g_cache_mu);
    io_service_t root_domain = get_cached_service_locked(&g_pm_root_svc, "IOPMrootDomain");
    pthread_mutex_unlock(&g_cache_mu);

    if (root_domain == IO_OBJECT_NULL) {
        return -1;
    }

    CFTypeRef prop = IORegistryEntryCreateCFProperty(root_domain, CFSTR("SleepDisabled"), kCFAllocatorDefault, 0);
    IOObjectRelease(root_domain);
    if (!prop) {
        return 0;
    }

    int result = -1;
    if (CFGetTypeID(prop) == CFBooleanGetTypeID()) {
        result = CFBooleanGetValue((CFBooleanRef)prop) ? 1 : 0;
    } else if (CFGetTypeID(prop) == CFNumberGetTypeID()) {
        int32_t v = 0;
        if (CFNumberGetValue((CFNumberRef)prop, kCFNumberSInt32Type, &v)) {
            result = (v != 0) ? 1 : 0;
        }
    }
    CFRelease(prop);
    return result;
}

int smc_get_peer_uid(int fd, uid_t *out_uid) {
    if (!out_uid) return -1;
    uid_t euid = 0;
    gid_t egid = 0;
    if (getpeereid(fd, &euid, &egid) != 0) {
        return -1;
    }
    *out_uid = euid;
    return 0;
}

int smc_get_peer_audit_token(int fd, void *out_token_buf, size_t buf_size) {
    if (!out_token_buf || buf_size != sizeof(audit_token_t)) {
        return -1;
    }
    audit_token_t token;
    memset(&token, 0, sizeof(token));
    socklen_t len = (socklen_t)sizeof(token);
    if (getsockopt(fd, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &len) != 0 || len != (socklen_t)sizeof(token)) {
        return -1;
    }
    memcpy(out_token_buf, &token, sizeof(token));
    return 0;
}

int smc_get_console_uid(uid_t *out_uid) {
    if (!out_uid) return -1;
    struct stat st;
    if (stat("/dev/console", &st) != 0) {
        return -1;
    }
    *out_uid = st.st_uid;
    return 0;
}

bool smc_get_boot_uuid(char *buf, size_t buf_len) {
    if (!buf || buf_len < 16) return false;
    size_t len = buf_len - 1;
    if (sysctlbyname("kern.bootsessionuuid", buf, &len, NULL, 0) != 0 || len == 0) {
        buf[0] = '\0';
        return false;
    }
    buf[len] = '\0';
    return true;
}

// --- Wake & Power Source listener via IORegisterForSystemPower + IOPSNotificationCreateRunLoopSource ---
typedef struct {
    pthread_mutex_t mu;
    pthread_cond_t cv;
    bool started;
    bool ready;
    bool stop_requested;
    pthread_t tid;
    smc_wake_callback_t wake_cb;
    smc_power_event_callback_t power_source_cb;
    void *ctx;
    io_connect_t root_port;
    IONotificationPortRef notify_port;
    io_object_t notifier;
    CFRunLoopRef run_loop;
} wake_listener_state_t;

static wake_listener_state_t g_wake_state = {
    .mu = PTHREAD_MUTEX_INITIALIZER,
    .cv = PTHREAD_COND_INITIALIZER,
    .started = false,
    .ready = false,
    .stop_requested = false,
    .wake_cb = NULL,
    .power_source_cb = NULL,
    .ctx = NULL,
    .root_port = IO_OBJECT_NULL,
    .notify_port = NULL,
    .notifier = IO_OBJECT_NULL,
    .run_loop = NULL,
};

static void power_callback(void *refcon, io_service_t service, natural_t msg_type, void *msg_arg) {
    (void)refcon;
    (void)service;
    switch (msg_type) {
        case kIOMessageCanSystemSleep:
        case kIOMessageSystemWillSleep: {
            pthread_mutex_lock(&g_wake_state.mu);
            io_connect_t port = g_wake_state.root_port;
            pthread_mutex_unlock(&g_wake_state.mu);
            if (port != IO_OBJECT_NULL) {
                IOAllowPowerChange(port, (intptr_t)msg_arg);
            }
            break;
        }
        case kIOMessageSystemHasPoweredOn: {
            pthread_mutex_lock(&g_wake_state.mu);
            smc_wake_callback_t cb = g_wake_state.wake_cb;
            void *ctx = g_wake_state.ctx;
            bool stopping = g_wake_state.stop_requested;
            pthread_mutex_unlock(&g_wake_state.mu);
            if (!stopping && cb) {
                cb(ctx);
            }
            break;
        }
        default:
            break;
    }
}

static void iops_power_source_callback(void *context) {
    (void)context;
    pthread_mutex_lock(&g_wake_state.mu);
    smc_power_event_callback_t cb = g_wake_state.power_source_cb;
    void *ctx = g_wake_state.ctx;
    bool stopping = g_wake_state.stop_requested;
    pthread_mutex_unlock(&g_wake_state.mu);
    if (!stopping && cb) {
        cb(ctx);
    }
}

static void *wake_thread_main(void *arg) {
    (void)arg;
    IONotificationPortRef notify_port = NULL;
    io_object_t notifier = IO_OBJECT_NULL;
    io_connect_t root_port = IORegisterForSystemPower(
        NULL,
        &notify_port,
        power_callback,
        &notifier
    );

    CFRunLoopSourceRef ps_src = IOPSNotificationCreateRunLoopSource(iops_power_source_callback, NULL);

    if (root_port == IO_OBJECT_NULL && ps_src == NULL) {
        pthread_mutex_lock(&g_wake_state.mu);
        g_wake_state.ready = true;
        pthread_cond_broadcast(&g_wake_state.cv);
        pthread_mutex_unlock(&g_wake_state.mu);
        return NULL;
    }

    CFRunLoopRef rl = CFRunLoopGetCurrent();
    CFRetain(rl);

    CFRunLoopSourceRef sys_src = NULL;
    if (notify_port != NULL) {
        sys_src = IONotificationPortGetRunLoopSource(notify_port);
        if (sys_src != NULL) {
            CFRunLoopAddSource(rl, sys_src, kCFRunLoopCommonModes);
        }
    }
    if (ps_src != NULL) {
        CFRunLoopAddSource(rl, ps_src, kCFRunLoopCommonModes);
    }

    pthread_mutex_lock(&g_wake_state.mu);
    g_wake_state.root_port = root_port;
    g_wake_state.notify_port = notify_port;
    g_wake_state.notifier = notifier;
    g_wake_state.run_loop = rl;
    g_wake_state.ready = true;
    bool should_stop = g_wake_state.stop_requested;
    pthread_cond_broadcast(&g_wake_state.cv);
    pthread_mutex_unlock(&g_wake_state.mu);

    if (!should_stop) {
        CFRunLoopRun();
    }

    if (ps_src != NULL) {
        CFRunLoopRemoveSource(rl, ps_src, kCFRunLoopCommonModes);
        CFRelease(ps_src);
    }
    if (sys_src != NULL) {
        CFRunLoopRemoveSource(rl, sys_src, kCFRunLoopCommonModes);
    }
    if (notifier != IO_OBJECT_NULL) {
        IODeregisterForSystemPower(&notifier);
    }
    if (notify_port != NULL) {
        IONotificationPortDestroy(notify_port);
    }
    if (root_port != IO_OBJECT_NULL) {
        IOServiceClose(root_port);
    }

    pthread_mutex_lock(&g_wake_state.mu);
    g_wake_state.root_port = IO_OBJECT_NULL;
    g_wake_state.notify_port = NULL;
    g_wake_state.notifier = IO_OBJECT_NULL;
    g_wake_state.run_loop = NULL;
    pthread_mutex_unlock(&g_wake_state.mu);

    CFRelease(rl);
    return NULL;
}

bool smc_start_power_event_listener(
    smc_wake_callback_t wake_cb,
    smc_power_event_callback_t power_source_cb,
    void *ctx
) {
    if (!wake_cb && !power_source_cb) return false;
    pthread_mutex_lock(&g_wake_state.mu);
    if (g_wake_state.started) {
        pthread_mutex_unlock(&g_wake_state.mu);
        return true;
    }
    g_wake_state.wake_cb = wake_cb;
    g_wake_state.power_source_cb = power_source_cb;
    g_wake_state.ctx = ctx;
    g_wake_state.ready = false;
    g_wake_state.stop_requested = false;

    if (pthread_create(&g_wake_state.tid, NULL, wake_thread_main, NULL) != 0) {
        g_wake_state.wake_cb = NULL;
        g_wake_state.power_source_cb = NULL;
        g_wake_state.ctx = NULL;
        pthread_mutex_unlock(&g_wake_state.mu);
        return false;
    }
    g_wake_state.started = true;
    pthread_mutex_unlock(&g_wake_state.mu);
    return true;
}

bool smc_start_wake_listener(smc_wake_callback_t cb, void *ctx) {
    return smc_start_power_event_listener(cb, NULL, ctx);
}

void smc_stop_wake_listener(void) {
    pthread_mutex_lock(&g_wake_state.mu);
    if (!g_wake_state.started) {
        pthread_mutex_unlock(&g_wake_state.mu);
        return;
    }
    g_wake_state.stop_requested = true;
    while (!g_wake_state.ready) {
        pthread_cond_wait(&g_wake_state.cv, &g_wake_state.mu);
    }
    CFRunLoopRef rl = g_wake_state.run_loop;
    if (rl != NULL) {
        CFRetain(rl);
    }
    pthread_t tid = g_wake_state.tid;
    pthread_mutex_unlock(&g_wake_state.mu);

    if (rl != NULL) {
        CFRunLoopStop(rl);
        CFRelease(rl);
    }
    pthread_join(tid, NULL);

    pthread_mutex_lock(&g_wake_state.mu);
    g_wake_state.started = false;
    g_wake_state.ready = false;
    g_wake_state.stop_requested = false;
    g_wake_state.wake_cb = NULL;
    g_wake_state.power_source_cb = NULL;
    g_wake_state.ctx = NULL;
    pthread_mutex_unlock(&g_wake_state.mu);
}

int smc_install_user_artifacts(
    uid_t uid,
    gid_t gid,
    const char *app_src,
    const char *cli_src,
    const char *home_dir
) {
    if (!app_src || !cli_src || !home_dir ||
        app_src[0] != '/' || cli_src[0] != '/' || home_dir[0] != '/') {
        return -1;
    }
    bool drop_privs = (geteuid() == 0);
    if (drop_privs && uid < 500) {
        return -1;
    }

    static const char *kScript =
        "set -eu\n"
        "APP_SRC=\"$1\"; CLI_SRC=\"$2\"; HOME_DIR=\"$3\"\n"
        "for p in \"$HOME_DIR\" \"$HOME_DIR/Applications\" \"$HOME_DIR/.local\" \"$HOME_DIR/.local/bin\" "
        "\"$HOME_DIR/Applications/MacDischarge.app\" \"$HOME_DIR/.local/bin/mac-discharge\"; do\n"
        "  [ ! -L \"$p\" ] || exit 2\n"
        "done\n"
        "[ ! -e \"$HOME_DIR/Applications/MacDischarge.app\" ] || [ -d \"$HOME_DIR/Applications/MacDischarge.app\" ] || exit 2\n"
        "[ ! -e \"$HOME_DIR/.local/bin/mac-discharge\" ] || [ -f \"$HOME_DIR/.local/bin/mac-discharge\" ] || exit 2\n"
        "mkdir -p \"$HOME_DIR/Applications\" \"$HOME_DIR/.local/bin\"\n"
        "[ ! -L \"$HOME_DIR/Applications\" ] && [ ! -L \"$HOME_DIR/.local/bin\" ] || exit 2\n"
        "APP_TMP=\"$HOME_DIR/Applications/.MacDischarge.app.tmp.$$\"\n"
        "APP_BAK=\"$HOME_DIR/Applications/.MacDischarge.app.bak.$$\"\n"
        "CLI_TMP=\"$HOME_DIR/.local/bin/.mac-discharge.tmp.$$\"\n"
        "rm -rf \"$APP_TMP\" \"$APP_BAK\" \"$CLI_TMP\"\n"
        "cp -RP \"$APP_SRC\" \"$APP_TMP\"\n"
        "cp -p \"$CLI_SRC\" \"$CLI_TMP\"\n"
        "chmod 0755 \"$CLI_TMP\"\n"
        "if [ -d \"$HOME_DIR/Applications/MacDischarge.app\" ]; then\n"
        "  mv \"$HOME_DIR/Applications/MacDischarge.app\" \"$APP_BAK\"\n"
        "fi\n"
        "if ! mv \"$APP_TMP\" \"$HOME_DIR/Applications/MacDischarge.app\"; then\n"
        "  [ -d \"$APP_BAK\" ] && mv \"$APP_BAK\" \"$HOME_DIR/Applications/MacDischarge.app\" || true\n"
        "  rm -rf \"$APP_TMP\" \"$CLI_TMP\"\n"
        "  exit 1\n"
        "fi\n"
        "if ! mv -f \"$CLI_TMP\" \"$HOME_DIR/.local/bin/mac-discharge\"; then\n"
        "  rm -rf \"$HOME_DIR/Applications/MacDischarge.app\" \"$CLI_TMP\"\n"
        "  [ -d \"$APP_BAK\" ] && mv \"$APP_BAK\" \"$HOME_DIR/Applications/MacDischarge.app\" || true\n"
        "  exit 1\n"
        "fi\n"
        "rm -rf \"$APP_BAK\"\n";

    pid_t pid = fork();
    if (pid < 0) {
        return -1;
    }
    if (pid == 0) {
        (void)setsid();
        int devnull = open("/dev/null", O_RDWR);
        if (devnull >= 0) {
            (void)dup2(devnull, STDIN_FILENO);
            (void)dup2(devnull, STDOUT_FILENO);
            (void)dup2(devnull, STDERR_FILENO);
            if (devnull > STDERR_FILENO) {
                close(devnull);
            }
        }
        if (drop_privs) {
            gid_t groups[1] = { gid };
            if (setgroups(1, groups) != 0) _exit(126);
            if (setgid(gid) != 0) _exit(126);
            if (setuid(uid) != 0) _exit(126);
            if (getuid() != uid || geteuid() != uid || getgid() != gid || getegid() != gid) {
                _exit(126);
            }
        }
        (void)chdir("/");
        char *const argv[] = {
            "/bin/sh",
            "-c",
            (char *)kScript,
            "sh",
            (char *)app_src,
            (char *)cli_src,
            (char *)home_dir,
            NULL
        };
        char *const envp[] = {
            "PATH=/usr/bin:/bin:/usr/sbin:/sbin",
            NULL
        };
        execve("/bin/sh", argv, envp);
        _exit(127);
    }

    int status = 0;
    struct timespec sleep_req = { 0, 100000000L }; // 100ms
    for (int i = 0; i < 300; i++) {
        pid_t w = waitpid(pid, &status, WNOHANG);
        if (w == pid) {
            if (WIFEXITED(status)) {
                return WEXITSTATUS(status);
            }
            return 128;
        }
        if (w < 0 && errno != EINTR) {
            return -1;
        }
        nanosleep(&sleep_req, NULL);
    }

    (void)kill(-pid, SIGKILL);
    (void)waitpid(pid, &status, 0);
    return 124;
}
