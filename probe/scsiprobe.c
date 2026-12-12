// scsiprobe.c —— 直接尝试打开外接硬盘盒的 SCSI 控制通道
// 目的：验证主机能否拿到该设备的底层 SCSI 任务接口（厂商命令的唯一入口）
// 只发送标准只读命令（INQUIRY / TEST UNIT READY），不会修改任何数据

#include <stdio.h>
#include <string.h>
#include <IOKit/IOKitLib.h>
#include <IOKit/IOCFPlugIn.h>
#include <IOKit/scsi/SCSITaskLib.h>
#include <CoreFoundation/CoreFoundation.h>

static void krname(kern_return_t kr) {
    if (kr == KERN_SUCCESS) printf("成功");
    else if (kr == kIOReturnNotPrivileged) printf("kIOReturnNotPrivileged（需要 root）");
    else if (kr == kIOReturnExclusiveAccess) printf("kIOReturnExclusiveAccess（设备被占用）");
    else if (kr == kIOReturnUnsupported) printf("kIOReturnUnsupported");
    else if (kr == kIOReturnNotPermitted) printf("kIOReturnNotPermitted");
    else if (kr == kIOReturnBadArgument) printf("kIOReturnBadArgument");
    else printf("0x%08x", kr);
}

int main(void) {
    io_iterator_t iter = 0;
    kern_return_t kr = IOServiceGetMatchingServices(
        kIOMasterPortDefault,
        IOServiceMatching("IOSCSIPeripheralDeviceType00"), &iter);
    if (kr != KERN_SUCCESS) { printf("找不到 SCSI 设备: 0x%x\n", kr); return 1; }

    io_service_t svc;
    int found = 0;
    while ((svc = IOIteratorNext(iter))) {
        CFTypeRef prod = IORegistryEntryCreateCFProperty(
            svc, CFSTR("Product Identification"), kCFAllocatorDefault, 0);
        char name[128] = "?";
        if (prod && CFGetTypeID(prod) == CFStringGetTypeID())
            CFStringGetCString((CFStringRef)prod, name, sizeof(name), kCFStringEncodingUTF8);
        if (prod) CFRelease(prod);

        printf("\n[设备] %s\n", name);
        found++;

        IOCFPlugInInterface **plugin = NULL;
        SInt32 score = 0;
        kr = IOCreatePlugInInterfaceForService(
            svc, kIOSCSITaskDeviceUserClientTypeID, kIOCFPlugInInterfaceID,
            &plugin, &score);
        printf("  IOCreatePlugInInterfaceForService: "); krname(kr); printf("\n");
        if (kr != KERN_SUCCESS || !plugin) { IOObjectRelease(svc); continue; }

        SCSITaskDeviceInterface **dev = NULL;
        HRESULT hr = (*plugin)->QueryInterface(
            plugin, CFUUIDGetUUIDBytes(kIOSCSITaskDeviceInterfaceID), (LPVOID *)&dev);
        printf("  QueryInterface(SCSITaskDevice): 0x%08x\n", (unsigned)hr);
        if (hr != S_OK || !dev) { (*plugin)->Release(plugin); IOObjectRelease(svc); continue; }

        IOReturn r = (*dev)->ObtainExclusiveAccess(dev);
        printf("  ObtainExclusiveAccess: "); krname(r); printf("\n");

        if (r == kIOReturnSuccess) {
            SCSITaskInterface **task = (*dev)->CreateSCSITask(dev);
            if (task) {
                // TEST UNIT READY (0x00) —— 只读、无副作用
                SCSICommandDescriptorBlock cdb; memset(&cdb, 0, sizeof(cdb));
                cdb[0] = 0x00;
                (*task)->SetCommandDescriptorBlock(task, cdb, 6);
                SCSI_Sense_Data sense; memset(&sense, 0, sizeof(sense));
                SCSITaskStatus status = 0; UInt64 realized = 0;
                IOReturn er = (*task)->ExecuteTaskSync(task, &sense, &status, &realized);
                printf("    TEST UNIT READY: IOReturn="); krname(er);
                printf("  SCSITaskStatus=%d\n", status);

                // INQUIRY (0x12)
                unsigned char buf[96]; memset(buf, 0, sizeof(buf));
                memset(&cdb, 0, sizeof(cdb));
                cdb[0] = 0x12; cdb[4] = sizeof(buf);
                IOVirtualRange range; range.address = (IOVirtualAddress)buf; range.length = sizeof(buf);
                (*task)->SetCommandDescriptorBlock(task, cdb, 6);
                (*task)->SetScatterGatherEntries(task, &range, 1, sizeof(buf), kSCSIDataTransfer_FromTargetToInitiator);
                er = (*task)->ExecuteTaskSync(task, &sense, &status, &realized);
                printf("    INQUIRY: IOReturn="); krname(er);
                printf("  SCSITaskStatus=%d\n", status);
                printf("    Vendor=%.8s Product=%.16s\n", buf + 8, buf + 16);
                (*task)->Release(task);
            }
            (*dev)->ReleaseExclusiveAccess(dev);
        }
        (*dev)->Release(dev);
        (*plugin)->Release(plugin);
        IOObjectRelease(svc);
    }
    IOObjectRelease(iter);
    if (!found) printf("没有枚举到可用的 SCSI 目标设备\n");
    return 0;
}
