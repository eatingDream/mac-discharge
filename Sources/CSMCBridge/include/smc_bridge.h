#ifndef SMC_BRIDGE_H
#define SMC_BRIDGE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <sys/types.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef uint32_t smc_handle_t;

typedef struct {
    bool smc_available;
    bool adapter_control_available;
    char adapter_key[5];
    uint8_t adapter_raw_byte;
    bool adapter_blocked;

    bool charge_inhibit_available;
    bool charge_inhibited;
    char charge_inhibit_key[5];

    int32_t battery_percent; // -1 if unknown / unreadable
    bool external_connected;
    bool raw_external_connected;
    bool ac_present_flag;
    bool physically_plugged_in;
    int32_t ac_port; // -1 if unplugged / unknown
    bool is_charging;

    double battery_watts;      // negative = discharging, positive = charging
    double adapter_watts;      // external power input in watts
    double system_load_watts;  // total system load in watts
    int32_t adapter_rated_watts;
    int32_t adapter_voltage_mv;
    int32_t adapter_current_ma;
    char adapter_protocol[32];
    int32_t time_remaining_minutes; // -1 if unavailable

    int32_t battery_voltage_mv;
    int32_t battery_amperage_ma;

    double battery_temp_c;      // °C when battery_temp_valid is true
    bool battery_temp_valid;    // true iff verified sensor is in [10.0, 85.0] °C
    bool battery_temp_fault;    // true iff sensor reported out-of-range (<10.0 or >85.0 °C) or fault
    bool clamshell_closed;      // true iff IOPMrootDomain AppleClamshellState is true

    int32_t design_capacity_mah;    // 0 if unavailable
    int32_t nominal_capacity_mah;   // 0 if unavailable
    int32_t raw_max_capacity_mah;   // 0 if unavailable
    int32_t cycle_count;            // -1 if unavailable
} smc_telemetry_t;

int smc_open(smc_handle_t *out_handle);
void smc_close(smc_handle_t handle);

int smc_read_adapter_blocked(
    smc_handle_t handle,
    bool *out_blocked,
    uint8_t *out_raw_val,
    char out_key[5]
);

// Writes adapter blocked state AND strictly verifies via read-back.
// Returns 0 ONLY when hardware read-back confirms requested state.
// Returns -4 on read-back mismatch/failure.
int smc_write_adapter_blocked(
    smc_handle_t handle,
    bool blocked,
    char out_used_key[5],
    int32_t *out_kr,
    int32_t *out_smc_res
);

// Writes battery charge-inhibit state (passthrough ceiling) with read-back verification.
// Returns 0 ONLY when hardware read-back confirms requested state.
// Returns -4 on read-back mismatch/failure.
int smc_write_charge_inhibited(
    smc_handle_t handle,
    bool inhibited,
    char out_used_key[5],
    int32_t *out_kr,
    int32_t *out_smc_res
);

int smc_read_telemetry(smc_handle_t handle, smc_telemetry_t *out_telemetry);

// Tri-state IOPMrootDomain SleepDisabled reader:
//   1  = SleepDisabled is true (sleep disabled)
//   0  = SleepDisabled is false (sleep enabled / normal)
//  -1  = read failure (cannot verify)
int smc_get_sleep_disabled(void);

int smc_get_peer_uid(int fd, uid_t *out_uid);

// Reads kernel-verified peer Mach audit_token_t via getsockopt(fd, SOL_LOCAL, LOCAL_PEERTOKEN, ...).
// out_token_buf must be sizeof(audit_token_t) (32 bytes). Returns 0 on success, -1 on error.
int smc_get_peer_audit_token(int fd, void *out_token_buf, size_t buf_size);

// Returns active console user UID (from /dev/console stat), or -1 on error.
int smc_get_console_uid(uid_t *out_uid);

// Reads kern.bootsessionuuid into buf. Returns true on success.
bool smc_get_boot_uuid(char *buf, size_t buf_len);

typedef void (*smc_wake_callback_t)(void *ctx);
typedef void (*smc_power_event_callback_t)(void *ctx);

bool smc_start_wake_listener(smc_wake_callback_t cb, void *ctx);
bool smc_start_power_event_listener(
    smc_wake_callback_t wake_cb,
    smc_power_event_callback_t power_source_cb,
    void *ctx
);
void smc_stop_wake_listener(void);

// Installs staged MacDischarge.app and mac-discharge CLI into home_dir/Applications and home_dir/.local/bin.
// When called by root (geteuid() == 0), drops kernel privileges to (uid, gid) (uid >= 500) before touching home_dir.
// Returns 0 on success, 2 on symlink rejection, or non-zero failure/timeout status.
int smc_install_user_artifacts(
    uid_t uid,
    gid_t gid,
    const char *app_src,
    const char *cli_src,
    const char *home_dir
);

#ifdef __cplusplus
}
#endif

#endif // SMC_BRIDGE_H
