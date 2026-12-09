#ifndef NVME_SMART_BRIDGE_H
#define NVME_SMART_BRIDGE_H

#include <stdint.h>
#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    bool success;
    uint8_t rawLog[512];        // Standard 512-byte NVMe SMART / Health Log Page (0x02)
    char model[128];
    char serial[128];
    char firmware[64];
    char matchedBSDName[32];
    char errorMessage[256];
} NVMeSMARTBridgeResult;

/// Queries the native macOS IOKit `IONVMeSMARTInterface` for the given BSD disk name (e.g. "disk0").
/// Walks up the IORegistry parent chain from the BSD media node to find the `NVMe SMART Capable`
/// controller/block device and calls `SMARTReadData` to retrieve the full 512-byte NVMe SMART log.
NVMeSMARTBridgeResult diskcraft_read_nvme_smart(const char *bsdName);

#ifdef __cplusplus
}
#endif

#endif /* NVME_SMART_BRIDGE_H */
