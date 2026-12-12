// scsiprobe2.c —— 枚举所有可能承载 SCSI 任务用户客户端的节点，找出唯一入口
#include <stdio.h>
#include <IOKit/IOKitLib.h>
#include <IOKit/IOCFPlugIn.h>
#include <IOKit/scsi/SCSITaskLib.h>
#include <CoreFoundation/CoreFoundation.h>

static void krname(kern_return_t kr) {
    if (kr == KERN_SUCCESS) printf("成功");
    else if (kr == kIOReturnNotPrivileged) printf("kIOReturnNotPrivileged(需要root)");
    else if (kr == kIOReturnExclusiveAccess) printf("kIOReturnExclusiveAccess(被占用)");
    else if (kr == kIOReturnUnsupported) printf("kIOReturnUnsupported");
    else if (kr == kIOReturnNotPermitted) printf("kIOReturnNotPermitted");
    else if (kr == kIOReturnBadArgument) printf("kIOReturnBadArgument");
    else if (kr == kIOReturnNoDevice) printf("kIOReturnNoDevice");
    else printf("0x%08x", kr);
}

int main(void) {
    const char *classes[] = {
        "IOSCSITargetDevice", "IOSCSIHierarchicalLogicalUnit",
        "IOBlockStorageServices", "IOBlockStorageDevice",
        "IOUSBMassStorageUASDriver", "IOUSBHostDevice",
        NULL
    };
    for (int i = 0; classes[i]; i++) {
        io_iterator_t iter = 0;
        kern_return_t kr = IOServiceGetMatchingServices(
            kIOMasterPortDefault, IOServiceMatching(classes[i]), &iter);
        if (kr != KERN_SUCCESS) { printf("[%s] 匹配失败 0x%x\n", classes[i], kr); continue; }
        io_service_t svc;
        int n = 0;
        while ((svc = IOIteratorNext(iter))) {
            n++;
            char cls[128] = "?";
            IOObjectGetClass(svc, cls);
            IOCFPlugInInterface **plugin = NULL;
            SInt32 score = 0;
            kern_return_t r = IOCreatePlugInInterfaceForService(
                svc, kIOSCSITaskDeviceUserClientTypeID, kIOCFPlugInInterfaceID,
                &plugin, &score);
            printf("[%s] 对象→ %-40s 创建SCSITask插件: ", classes[i], cls);
            krname(r); printf("\n");
            if (plugin) (*plugin)->Release(plugin);
            IOObjectRelease(svc);
        }
        IOObjectRelease(iter);
        printf("  └ %s 命中 %d 个\n", classes[i], n);
    }
    return 0;
}
