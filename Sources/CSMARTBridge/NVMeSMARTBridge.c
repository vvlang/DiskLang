#include "NVMeSMARTBridge.h"
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <IOKit/IOCFPlugIn.h>
#include <string.h>
#include <stdio.h>

// Apple IOKit NVMeSMARTLib UUIDs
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
    (*plugIn)->Release(plugIn);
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

    // 1. Find the exact IOMedia node for bsdName (e.g. "disk0")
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

    // Walk up the IOService parent chain looking for a service with "NVMe SMART Capable"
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

        // Also try direct plugin instantiation on NVMe controller/device nodes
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
        if (pr != KERN_SUCCESS) break;
        current = parent;
    }

    IOObjectRelease(media);

    if (result.errorMessage[0] == '\0') {
        snprintf(result.errorMessage, sizeof(result.errorMessage),
                 "设备 %s 未暴露原生 NVMe SMART 接口（可能是虚拟盘、SATA 或未透传 SMART 的 USB 桥接盒）", bsdName);
    }
    return result;
}
