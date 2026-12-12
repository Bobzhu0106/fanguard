// fanctl.c —— Mac 内置风扇读取/控制（SMC）
// 读取：无需权限
// 写入：需要 root（AppleSMC 用户客户端对写操作要求特权）
//
// 用法：
//   fanctl read
//   fanctl set <rpm>     (需要 root)
//   fanctl auto          (需要 root)
//   fanctl test <rpm> <秒> (需要 root，测试后自动恢复 auto)

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <IOKit/IOKitLib.h>
#include <CoreFoundation/CoreFoundation.h>

typedef unsigned char UInt8;
typedef unsigned short UInt16;
typedef unsigned int UInt32;

#define KERNEL_INDEX_SMC    2
#define SMC_CMD_READ_BYTES  5
#define SMC_CMD_WRITE_BYTES 6
#define SMC_CMD_READ_KEYINFO 9

typedef struct { char major, minor, build, reserved[1]; UInt16 release; } SMCKeyData_vers_t;
typedef struct { UInt16 version, length; UInt32 cpuPLimit, gpuPLimit, memPLimit; } SMCKeyData_pLimitData_t;
typedef struct { UInt32 dataSize; UInt32 dataType; char dataAttributes; } SMCKeyData_keyInfo_t;
typedef unsigned char SMCBytes_t[32];
typedef char UInt32Char_t[5];

typedef struct {
    UInt32 key;
    SMCKeyData_vers_t vers;
    SMCKeyData_pLimitData_t pLimitData;
    SMCKeyData_keyInfo_t keyInfo;
    char result;
    char status;
    char data8;
    UInt32 data32;
    SMCBytes_t bytes;
} SMCKeyData_t;

typedef struct {
    UInt32Char_t key;
    UInt32 dataSize;
    UInt32Char_t dataType;
    SMCBytes_t bytes;
} SMCVal_t;

static io_connect_t g_conn = 0;

static UInt32 fourcc(const char *s) {
    return ((UInt32)(unsigned char)s[0] << 24) | ((UInt32)(unsigned char)s[1] << 16) |
           ((UInt32)(unsigned char)s[2] << 8)  |  (UInt32)(unsigned char)s[3];
}

static kern_return_t smc_call(int index, SMCKeyData_t *in, SMCKeyData_t *out) {
    size_t outSize = sizeof(SMCKeyData_t);
    return IOConnectCallStructMethod(g_conn, index, in, sizeof(SMCKeyData_t), out, &outSize);
}

static kern_return_t smc_open(void) {
    io_service_t service = IOServiceGetMatchingService(kIOMasterPortDefault,
                                                       IOServiceMatching("AppleSMC"));
    if (!service) return kIOReturnNotFound;
    kern_return_t r = IOServiceOpen(service, mach_task_self(), 0, &g_conn);
    IOObjectRelease(service);
    return r;
}

static kern_return_t smc_read_key(const char *key, SMCVal_t *val) {
    SMCKeyData_t in, out;
    memset(&in, 0, sizeof in);
    memset(&out, 0, sizeof out);
    memset(val, 0, sizeof *val);
    strncpy(val->key, key, 4);

    in.key = fourcc(key);
    in.data8 = SMC_CMD_READ_KEYINFO;
    kern_return_t r = smc_call(KERNEL_INDEX_SMC, &in, &out);
    if (r != kIOReturnSuccess) return r;
    if (out.keyInfo.dataSize > 32) return kIOReturnBadArgument;

    val->dataSize = out.keyInfo.dataSize;
    val->dataType[0] = (char)(out.keyInfo.dataType >> 24);
    val->dataType[1] = (char)(out.keyInfo.dataType >> 16);
    val->dataType[2] = (char)(out.keyInfo.dataType >> 8);
    val->dataType[3] = (char)(out.keyInfo.dataType);
    val->dataType[4] = 0;

    memset(&in, 0, sizeof in);
    memset(&out, 0, sizeof out);
    in.key = fourcc(key);
    in.keyInfo.dataSize = val->dataSize;
    in.data8 = SMC_CMD_READ_BYTES;
    r = smc_call(KERNEL_INDEX_SMC, &in, &out);
    if (r != kIOReturnSuccess) return r;
    memcpy(val->bytes, out.bytes, 32);
    return kIOReturnSuccess;
}

static kern_return_t smc_write_key(const char *key, const void *data, UInt32 size) {
    SMCVal_t info;
    kern_return_t r = smc_read_key(key, &info);
    if (r != kIOReturnSuccess) return r;

    SMCKeyData_t in, out;
    memset(&in, 0, sizeof in);
    memset(&out, 0, sizeof out);
    in.key = fourcc(key);
    in.data8 = SMC_CMD_WRITE_BYTES;
    in.keyInfo.dataSize = info.dataSize;
    memcpy(in.bytes, data, size > 32 ? 32 : size);
    return smc_call(KERNEL_INDEX_SMC, &in, &out);
}

static float val_to_float(const SMCVal_t *v) {
    if (v->dataSize == 4 && memcmp(v->dataType, "flt ", 4) == 0) {
        float f;
        memcpy(&f, v->bytes, 4);
        return f;
    }
    if (v->dataSize == 2 && memcmp(v->dataType, "fpe2", 4) == 0)
        return (float)((v->bytes[0] << 8) | v->bytes[1]) / 4.0f;
    if (v->dataSize == 1)
        return (float)v->bytes[0];
    return -1.0f;
}

static int write_float(const char *key, float f) {
    float le = f;
    return smc_write_key(key, &le, 4) == kIOReturnSuccess ? 0 : -1;
}

int main(int argc, char **argv) {
    if (argc < 2) {
        fprintf(stderr, "usage: fanctl read | set <rpm> | auto | test <rpm> <sec>\n");
        return 64;
    }
    kern_return_t r = smc_open();
    if (r != kIOReturnSuccess) {
        fprintf(stderr, "open AppleSMC failed: 0x%08x (需要权限?)\n", r);
        return 2;
    }

    const char *cmd = argv[1];

    if (strcmp(cmd, "read") == 0) {
        SMCVal_t num, ac, mn, mx, md;
        if (smc_read_key("FNum", &num) != kIOReturnSuccess) { printf("no fan\n"); return 1; }
        int fans = num.bytes[0];
        printf("fans=%d\n", fans);
        for (int i = 0; i < fans; i++) {
            char k[5];
            snprintf(k, 5, "F%dAc", i); smc_read_key(k, &ac);
            snprintf(k, 5, "F%dMn", i); smc_read_key(k, &mn);
            snprintf(k, 5, "F%dMx", i); smc_read_key(k, &mx);
            snprintf(k, 5, "F%dMd", i); kern_return_t rm = smc_read_key(k, &md);
            if (rm != kIOReturnSuccess) { snprintf(k, 5, "F%0dmd", i); smc_read_key(k, &md); }
            float m = val_to_float(&md);
            char kt[5]; snprintf(kt, 5, "F%dTg", i);
            SMCVal_t tg; smc_read_key(kt, &tg);
            printf("fan%d rpm=%.0f min=%.0f max=%.0f target=%.0f mode=%s\n", i,
                   val_to_float(&ac), val_to_float(&mn), val_to_float(&mx),
                   val_to_float(&tg),
                   m == 1 ? "manual" : (m == 3 ? "system" : "auto"));
        }
        return 0;
    }

    if (strcmp(cmd, "temps") == 0) {
        const char *ck[] = {"Tp01", "Tp05", "Tp09", "Tp0P", "Te05", "Tp0D"};
        float cpu = -1;
        for (int i = 0; i < 6; i++) {
            SMCVal_t v;
            if (smc_read_key(ck[i], &v) == kIOReturnSuccess &&
                v.dataSize == 4 && memcmp(v.dataType, "flt ", 4) == 0) {
                float f = val_to_float(&v);
                if (f > cpu) cpu = f;
            }
        }
        float gpu = -1;
        SMCVal_t g;
        if (smc_read_key("Tg0P", &g) == kIOReturnSuccess && g.dataSize == 4)
            gpu = val_to_float(&g);
        printf("cpu=%.0f gpu=%.0f\n", cpu, gpu);
        return 0;
    }

    if (strcmp(cmd, "set") == 0 || strcmp(cmd, "test") == 0) {
        float rpm = (argc >= 3) ? atof(argv[2]) : 2000.0f;
        SMCVal_t mn, mx;
        float lo = 1000, hi = 4900;
        if (smc_read_key("F0Mn", &mn) == kIOReturnSuccess) lo = val_to_float(&mn);
        if (smc_read_key("F0Mx", &mx) == kIOReturnSuccess) hi = val_to_float(&mx);
        if (rpm < lo) rpm = lo;
        if (rpm > hi) rpm = hi;

        /* 切手动：先直写 F0Md=1；失败则尝试 Ftst 解锁后重试 */
        unsigned char one = 1;
        kern_return_t w = smc_write_key("F0Md", &one, 1);
        if (w != kIOReturnSuccess) {
            unsigned char t = 1;
            kern_return_t ft = smc_write_key("Ftst", &t, 1);
            if (ft == kIOReturnSuccess) {
                usleep(500000);
                for (int i = 0; i < 20 && w != kIOReturnSuccess; i++) {
                    w = smc_write_key("F0Md", &one, 1);
                    if (w != kIOReturnSuccess) usleep(100000);
                }
            }
            if (w != kIOReturnSuccess) {
                fprintf(stderr, "set manual mode failed: 0x%08x%s\n", w,
                        w == 0xe00002c1 ? " (kIOReturnNotPrivileged，需要 root)" : "");
                return 2;
            }
        }

        if (write_float("F0Tg", rpm) != 0) {
            fprintf(stderr, "set target failed\n");
            unsigned char zero = 0; smc_write_key("F0Md", &zero, 1);
            return 3;
        }
        printf("target=%.0f rpm\n", rpm);

        if (strcmp(cmd, "test") == 0) {
            int sec = (argc >= 4) ? atoi(argv[3]) : 4;
            sleep(sec);
            SMCVal_t ac;
            smc_read_key("F0Ac", &ac);
            printf("actual=%.0f rpm\n", val_to_float(&ac));
            unsigned char zero = 0;
            kern_return_t ar = smc_write_key("F0Md", &zero, 1);
            usleep(1500000); /* SMC 模式切换有延迟，等一等再回读 */
            SMCVal_t md;
            smc_read_key("F0Md", &md);
            printf("auto write=0x%08x final_mode=%s\n", ar,
                   val_to_float(&md) == 1 ? "manual" : "auto");
            smc_read_key("F0Ac", &ac);
            printf("final_rpm=%.0f\n", val_to_float(&ac));
            fflush(stdout);
        }
        return 0;
    }

    if (strcmp(cmd, "auto") == 0) {
        unsigned char zero = 0;
        kern_return_t w = smc_write_key("F0Md", &zero, 1);
        usleep(1500000);
        SMCVal_t md;
        smc_read_key("F0Md", &md);
        float m = val_to_float(&md);
        if (m == 1) { /* 再试一次 */
            w = smc_write_key("F0Md", &zero, 1);
            usleep(1500000);
            smc_read_key("F0Md", &md);
            m = val_to_float(&md);
        }
        printf("auto write=0x%08x mode=%s\n", w, m == 1 ? "manual" : "auto");
        if (m == 1) {
            fprintf(stderr, "恢复自动失败（SMC 返回 0x%08x）\n", w);
            return 4;
        }
        fflush(stdout);
        return 0;
    }

    if (strcmp(cmd, "auto-fast") == 0) {
        unsigned char zero = 0;
        kern_return_t w = smc_write_key("F0Md", &zero, 1);
        return w == kIOReturnSuccess ? 0 : 2;
    }

    fprintf(stderr, "unknown command\n");
    return 64;
}
