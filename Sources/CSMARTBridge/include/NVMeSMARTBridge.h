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

    // USB & SCSI Hardware Telemetry (available even when macOS blocks USB SMART passthrough)
    bool hasUSBInfo;
    uint16_t usbVendorID;
    uint16_t usbProductID;
    uint16_t usbBcdDevice;
    uint32_t usbSpeed;          // 0=Low, 1=Full, 2=High(480M), 3=Super(5G), 4=Super+(10G), 5=Super+20G
    char usbVendorName[128];
    char usbProductName[128];
    char usbSerialNumber[128];
    char scsiVendor[64];
    char scsiProduct[64];
    char scsiRevision[32];

    // IOBlockStorageDriver Live I/O Health Statistics
    bool hasIOStats;
    uint64_t bytesRead;
    uint64_t bytesWritten;
    uint64_t opsRead;
    uint64_t opsWritten;
    uint64_t errorsRead;
    uint64_t errorsWritten;
    uint64_t retriesRead;
    uint64_t retriesWritten;

    // IOStorageFeatures (TRIM / UNMAP capability reported by macOS kernel)
    bool hasStorageFeatures;
    bool trimUnmapSupported;
    bool queuedFlushSupported;
} NVMeSMARTBridgeResult;

/// Queries the native macOS IOKit `IONVMeSMARTInterface`, USB/SCSI descriptors,
/// `IOBlockStorageDriver` live I/O statistics, and TRIM/UNMAP support for the given BSD disk name.
NVMeSMARTBridgeResult diskcraft_read_nvme_smart(const char *bsdName);

/// Fast lightweight check for macOS kernel TRIM / UNMAP support (`IOStorageFeatures["Unmap"]`).
/// Returns: 1 = Supported, 0 = Not Supported, -1 = Unknown.
int diskcraft_check_trim_support(const char *bsdName);

#ifdef __cplusplus
}
#endif

#endif /* NVME_SMART_BRIDGE_H */
