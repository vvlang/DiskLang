#include "NVMeSMARTBridge.h"
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <IOKit/IOCFPlugIn.h>
#include <string.h>
#include <stdio.h>

#define kDiskLangNVMeSMARTUserClientTypeID CFUUIDGetConstantUUIDWithBytes(NULL, \
    0xAA, 0x0F, 0xA6, 0xF9, 0xC2, 0xD6, 0x45, 0x7F, \
    0xB1, 0x0B, 0x59, 0xA1, 0x32, 0x53, 0x29, 0x2F)

#define kDiskLangNVMeSMARTInterfaceID CFUUIDGetConstantUUIDWithBytes(NULL, \
    0xCC, 0xD1, 0xDB, 0x19, 0xFD, 0x9A, 0x4D, 0xAF, \
    0xBF, 0x95, 0x12, 0x45, 0x4B, 0x23, 0x0A, 0xB6)

typedef struct {
    IUNKNOWN_C_GUTS;
    UInt16 version;
    UInt16 revision;
    IOReturn (*SMARTReadData)(void *interface, void *data);
    IOReturn (*GetIdentifyData)(void *interface, void *data, uint32_t inNamespace);
    IOReturn (*GetLogPage)(void *interface, void *data, uint32_t inLogPageId, uint32_t inNumDWords);
} DiskLangIONVMeSMARTInterface;

static void copy_cfstring_prop(io_registry_entry_t entry, CFStringRef key, char *dst, size_t dstSize) {
    if (dst[0] != '\0') return;
    CFTypeRef ref = IORegistryEntrySearchCFProperty(
        entry,
        kIOServicePlane,
        key,
        kCFAllocatorDefault,
        kIORegistryIterateRecursively | kIORegistryIterateParents
    );
    if (!ref) return;
    if (CFGetTypeID(ref) == CFStringGetTypeID()) {
        CFStringGetCString((CFStringRef)ref, dst, (CFIndex)dstSize, kCFStringEncodingUTF8);
    }
    CFRelease(ref);
}

static bool read_cfnumber_u64(io_registry_entry_t entry, CFStringRef key, uint64_t *outVal) {
    CFTypeRef ref = IORegistryEntrySearchCFProperty(
        entry,
        kIOServicePlane,
        key,
        kCFAllocatorDefault,
        kIORegistryIterateRecursively | kIORegistryIterateParents
    );
    if (!ref) return false;
    bool ok = false;
    if (CFGetTypeID(ref) == CFNumberGetTypeID()) {
        int64_t v = 0;
        if (CFNumberGetValue((CFNumberRef)ref, kCFNumberSInt64Type, &v) && v >= 0) {
            *outVal = (uint64_t)v;
            ok = true;
        }
    }
    CFRelease(ref);
    return ok;
}

static uint64_t dict_u64(CFDictionaryRef dict, CFStringRef key) {
    CFTypeRef val = CFDictionaryGetValue(dict, key);
    if (!val || CFGetTypeID(val) != CFNumberGetTypeID()) return 0;
    int64_t v = 0;
    if (CFNumberGetValue((CFNumberRef)val, kCFNumberSInt64Type, &v) && v >= 0) {
        return (uint64_t)v;
    }
    return 0;
}

static bool dict_bool(CFDictionaryRef dict, CFStringRef key) {
    CFTypeRef val = CFDictionaryGetValue(dict, key);
    if (!val || CFGetTypeID(val) != CFBooleanGetTypeID()) return false;
    return CFBooleanGetValue((CFBooleanRef)val);
}

static void populate_storage_features(io_registry_entry_t media, NVMeSMARTBridgeResult *out) {
    CFTypeRef featRef = IORegistryEntrySearchCFProperty(
        media,
        kIOServicePlane,
        CFSTR("IOStorageFeatures"),
        kCFAllocatorDefault,
        kIORegistryIterateRecursively | kIORegistryIterateParents
    );
    if (featRef) {
        if (CFGetTypeID(featRef) == CFDictionaryGetTypeID()) {
            CFDictionaryRef d = (CFDictionaryRef)featRef;
            out->hasStorageFeatures = true;
            out->trimUnmapSupported = dict_bool(d, CFSTR("Unmap"));
            out->queuedFlushSupported = dict_bool(d, CFSTR("QueuedFlush"));
        }
        CFRelease(featRef);
    }

    // Also check explicit "TRIM Support" boolean if present on parent controller/protocol
    if (!out->trimUnmapSupported) {
        CFTypeRef trimRef = IORegistryEntrySearchCFProperty(
            media,
            kIOServicePlane,
            CFSTR("TRIM Support"),
            kCFAllocatorDefault,
            kIORegistryIterateRecursively | kIORegistryIterateParents
        );
        if (trimRef) {
            if (CFGetTypeID(trimRef) == CFBooleanGetTypeID() && CFBooleanGetValue((CFBooleanRef)trimRef)) {
                out->hasStorageFeatures = true;
                out->trimUnmapSupported = true;
            }
            CFRelease(trimRef);
        }
    }
}

static void populate_usb_and_io_stats(io_registry_entry_t media, NVMeSMARTBridgeResult *out) {
    populate_storage_features(media, out);
    // 1. USB & SCSI descriptors via parent search
    uint64_t vid = 0, pid = 0, bcd = 0, spd = 0;
    if (read_cfnumber_u64(media, CFSTR("idVendor"), &vid) &&
        read_cfnumber_u64(media, CFSTR("idProduct"), &pid)) {
        out->hasUSBInfo = true;
        out->usbVendorID = (uint16_t)vid;
        out->usbProductID = (uint16_t)pid;
        if (read_cfnumber_u64(media, CFSTR("bcdDevice"), &bcd)) {
            out->usbBcdDevice = (uint16_t)bcd;
        }
        if (read_cfnumber_u64(media, CFSTR("USBSpeed"), &spd)) {
            out->usbSpeed = (uint32_t)spd;
        }
        copy_cfstring_prop(media, CFSTR("USB Vendor Name"), out->usbVendorName, sizeof(out->usbVendorName));
        copy_cfstring_prop(media, CFSTR("kUSBVendorString"), out->usbVendorName, sizeof(out->usbVendorName));
        copy_cfstring_prop(media, CFSTR("USB Product Name"), out->usbProductName, sizeof(out->usbProductName));
        copy_cfstring_prop(media, CFSTR("kUSBProductString"), out->usbProductName, sizeof(out->usbProductName));
        copy_cfstring_prop(media, CFSTR("USB Serial Number"), out->usbSerialNumber, sizeof(out->usbSerialNumber));
        copy_cfstring_prop(media, CFSTR("kUSBSerialNumberString"), out->usbSerialNumber, sizeof(out->usbSerialNumber));
    }

    copy_cfstring_prop(media, CFSTR("Vendor Identification"), out->scsiVendor, sizeof(out->scsiVendor));
    copy_cfstring_prop(media, CFSTR("Product Identification"), out->scsiProduct, sizeof(out->scsiProduct));
    copy_cfstring_prop(media, CFSTR("Product Revision Level"), out->scsiRevision, sizeof(out->scsiRevision));

    // 2. IOBlockStorageDriver Statistics dictionary (walk parent chain)
    io_registry_entry_t cur = media;
    IOObjectRetain(cur);
    for (int depth = 0; depth < 6 && cur != IO_OBJECT_NULL; depth++) {
        CFTypeRef statsRef = IORegistryEntryCreateCFProperty(cur, CFSTR("Statistics"), kCFAllocatorDefault, 0);
        if (statsRef) {
            if (CFGetTypeID(statsRef) == CFDictionaryGetTypeID()) {
                CFDictionaryRef d = (CFDictionaryRef)statsRef;
                out->hasIOStats = true;
                out->bytesRead = dict_u64(d, CFSTR("Bytes (Read)"));
                out->bytesWritten = dict_u64(d, CFSTR("Bytes (Write)"));
                out->opsRead = dict_u64(d, CFSTR("Operations (Read)"));
                out->opsWritten = dict_u64(d, CFSTR("Operations (Write)"));
                out->errorsRead = dict_u64(d, CFSTR("Errors (Read)"));
                out->errorsWritten = dict_u64(d, CFSTR("Errors (Write)"));
                out->retriesRead = dict_u64(d, CFSTR("Retries (Read)"));
                out->retriesWritten = dict_u64(d, CFSTR("Retries (Write)"));
                CFRelease(statsRef);
                IOObjectRelease(cur);
                return;
            }
            CFRelease(statsRef);
        }
        io_registry_entry_t parent = IO_OBJECT_NULL;
        kern_return_t pr = IORegistryEntryGetParentEntry(cur, kIOServicePlane, &parent);
        IOObjectRelease(cur);
        cur = IO_OBJECT_NULL;
        if (pr != KERN_SUCCESS) break;
        cur = parent;
    }
    if (cur != IO_OBJECT_NULL) {
        IOObjectRelease(cur);
    }
}

static bool try_read_smart_from_service(io_service_t service, NVMeSMARTBridgeResult *out) {
    IOCFPlugInInterface **plugIn = NULL;
    SInt32 score = 0;
    kern_return_t kr = IOCreatePlugInInterfaceForService(
        service,
        kDiskLangNVMeSMARTUserClientTypeID,
        kIOCFPlugInInterfaceID,
        &plugIn,
        &score
    );
    if (kr != KERN_SUCCESS || !plugIn) {
        return false;
    }

    DiskLangIONVMeSMARTInterface **smartIf = NULL;
    HRESULT hr = (*plugIn)->QueryInterface(
        plugIn,
        CFUUIDGetUUIDBytes(kDiskLangNVMeSMARTInterfaceID),
        (LPVOID *)&smartIf
    );
    bool ok = false;
    if (hr == S_OK && smartIf) {
        IOReturn ret = (*smartIf)->SMARTReadData(smartIf, out->rawLog);
        if (ret == kIOReturnSuccess) {
            ok = true;
            copy_cfstring_prop(service, CFSTR("Model Number"), out->model, sizeof(out->model));
            copy_cfstring_prop(service, CFSTR("Device Model"), out->model, sizeof(out->model));
            copy_cfstring_prop(service, CFSTR("Serial Number"), out->serial, sizeof(out->serial));
            copy_cfstring_prop(service, CFSTR("Firmware Revision"), out->firmware, sizeof(out->firmware));
            copy_cfstring_prop(service, CFSTR("Revision"), out->firmware, sizeof(out->firmware));
        } else {
            snprintf(out->errorMessage, sizeof(out->errorMessage), "SMARTReadData returned 0x%08x", ret);
        }
        (*smartIf)->Release(smartIf);
    }
    IODestroyPlugInInterface(plugIn);
    return ok;
}

NVMeSMARTBridgeResult diskcraft_read_nvme_smart(const char *bsdName) {
    NVMeSMARTBridgeResult result;
    memset(&result, 0, sizeof(result));

    if (!bsdName || bsdName[0] == '\0') {
        snprintf(result.errorMessage, sizeof(result.errorMessage), "Empty BSD disk name");
        return result;
    }

    snprintf(result.matchedBSDName, sizeof(result.matchedBSDName), "%s", bsdName);

    CFMutableDictionaryRef matching = IOBSDNameMatching(kIOMainPortDefault, 0, bsdName);
    if (!matching) {
        snprintf(result.errorMessage, sizeof(result.errorMessage), "IOBSDNameMatching failed for %s", bsdName);
        return result;
    }

    io_service_t media = IOServiceGetMatchingService(kIOMainPortDefault, matching);
    if (!media) {
        snprintf(result.errorMessage, sizeof(result.errorMessage), "No IOKit service found for %s", bsdName);
        return result;
    }

    // Always collect USB/SCSI descriptors and IOBlockStorageDriver live I/O statistics!
    populate_usb_and_io_stats(media, &result);

    // Walk up the IOService parent chain looking for NVMe SMART interface
    io_registry_entry_t current = media;
    IOObjectRetain(current);

    for (int depth = 0; depth < 12 && current != IO_OBJECT_NULL; depth++) {
        CFTypeRef capable = IORegistryEntryCreateCFProperty(
            current,
            CFSTR("NVMe SMART Capable"),
            kCFAllocatorDefault,
            0
        );
        if (capable) {
            CFRelease(capable);
            if (try_read_smart_from_service(current, &result)) {
                result.success = true;
                IOObjectRelease(current);
                IOObjectRelease(media);
                return result;
            }
        }

        if (IOObjectConformsTo(current, "IONVMeController") ||
            IOObjectConformsTo(current, "IONVMeBlockStorageDevice") ||
            IOObjectConformsTo(current, "AppleANS3NVMeController")) {
            if (try_read_smart_from_service(current, &result)) {
                result.success = true;
                IOObjectRelease(current);
                IOObjectRelease(media);
                return result;
            }
        }

        io_registry_entry_t parent = IO_OBJECT_NULL;
        kern_return_t pr = IORegistryEntryGetParentEntry(current, kIOServicePlane, &parent);
        IOObjectRelease(current);
        current = IO_OBJECT_NULL;
        if (pr != KERN_SUCCESS) break;
        current = parent;
    }
    if (current != IO_OBJECT_NULL) {
        IOObjectRelease(current);
    }

    IOObjectRelease(media);

    if (result.errorMessage[0] == '\0') {
        snprintf(result.errorMessage, sizeof(result.errorMessage),
                 "设备 %s 未暴露原生 NVMe SMART 接口（macOS IOUSBMassStorageDriver 屏蔽了普通 USB 硬盘盒的 S.M.A.R.T. 透传）", bsdName);
    }
    return result;
}

int diskcraft_check_trim_support(const char *bsdName) {
    if (!bsdName || bsdName[0] == '\0') return -1;
    CFMutableDictionaryRef matching = IOBSDNameMatching(kIOMainPortDefault, 0, bsdName);
    if (!matching) return -1;
    io_service_t media = IOServiceGetMatchingService(kIOMainPortDefault, matching);
    if (!media) return -1;

    NVMeSMARTBridgeResult tmp;
    memset(&tmp, 0, sizeof(tmp));
    populate_storage_features(media, &tmp);
    IOObjectRelease(media);

    if (!tmp.hasStorageFeatures) return -1;
    return tmp.trimUnmapSupported ? 1 : 0;
}
