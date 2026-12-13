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
#define SMC_CMD_READ_INDEX 8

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


static int smc_key_count(void) {
    SMCVal_t v;
    if (smc_read_key("#KEY", &v) != kIOReturnSuccess) return 0;
    if (v.dataSize == 4)
        return (v.bytes[0] << 24) | (v.bytes[1] << 16) | (v.bytes[2] << 8) | v.bytes[3];
    return 0;
}

static int smc_key_at(int idx, char key[5]) {
    SMCKeyData_t in, out;
    memset(&in, 0, sizeof in);
    memset(&out, 0, sizeof out);
    in.data8 = SMC_CMD_READ_INDEX;
    in.data32 = idx;
    if (smc_call(KERNEL_INDEX_SMC, &in, &out) != kIOReturnSuccess) return -1;
    key[0] = (char)(out.key >> 24);
    key[1] = (char)(out.key >> 16);
    key[2] = (char)(out.key >> 8);
    key[3] = (char)(out.key);
    key[4] = 0;
    return 0;
}

static float smc_val_float(const SMCVal_t *v) {
    if (v->dataSize == 4 && memcmp(v->dataType, "flt ", 4) == 0) {
        float f; memcpy(&f, v->bytes, 4); return f;
    }
    if (v->dataSize == 2 && memcmp(v->dataType, "sp78", 4) == 0) {
        int raw = (int8_t)v->bytes[0] * 256 + v->bytes[1];
        return raw / 256.0f;
    }
    if (v->dataSize == 2 && memcmp(v->dataType, "fpe2", 4) == 0)
        return ((v->bytes[0] << 8) | v->bytes[1]) / 4.0f;
    return -999.0f;
}


// 模式键大小写随代际变化：M5 是 F0md/F1md（小写），M1/M4 是 F0Md（大写）。
// 每个风扇独立探测：优先小写，读不到再回退大写。
static char g_mode_key[8][5];
static int  g_mode_known[8];

static const char *mode_key_for(int fan) {
    if (fan < 0 || fan >= 8) fan = 0;
    if (g_mode_known[fan]) return g_mode_key[fan];

    char lower[5], upper[5];
    snprintf(lower, 5, "F%dmd", fan);
    snprintf(upper, 5, "F%dMd", fan);
    const char *cands[2] = {lower, upper};
    for (int i = 0; i < 2; i++) {
        SMCVal_t v;
        if (smc_read_key(cands[i], &v) == kIOReturnSuccess && v.dataSize > 0) {
            strncpy(g_mode_key[fan], cands[i], 4);
            g_mode_key[fan][4] = 0;
            g_mode_known[fan] = 1;
            return g_mode_key[fan];
        }
    }
    strncpy(g_mode_key[fan], upper, 4);
    g_mode_key[fan][4] = 0;
    g_mode_known[fan] = 1;
    return g_mode_key[fan];
}

static int fan_count(void) {
    SMCVal_t v;
    if (smc_read_key("FNum", &v) != kIOReturnSuccess) return 1;
    return v.bytes[0] > 0 ? v.bytes[0] : 1;
}

static int ftst_available(void) {
    SMCVal_t v;
    return smc_read_key("Ftst", &v) == kIOReturnSuccess && v.dataSize > 0;
}

static int set_fan_manual(int fan, float rpm) {
    char k[5];
    SMCVal_t mn, mx;
    float lo = 1000, hi = 6000;
    snprintf(k, 5, "F%dMn", fan); if (smc_read_key(k, &mn) == kIOReturnSuccess) lo = val_to_float(&mn);
    snprintf(k, 5, "F%dMx", fan); if (smc_read_key(k, &mx) == kIOReturnSuccess) hi = val_to_float(&mx);
    if (rpm < lo) rpm = lo;
    if (rpm > hi) rpm = hi;

    unsigned char one = 1;
    kern_return_t w = smc_write_key(mode_key_for(fan), &one, 1);
    if (w != kIOReturnSuccess && ftst_available()) {
        unsigned char t = 1;
        if (smc_write_key("Ftst", &t, 1) == kIOReturnSuccess) {
            usleep(500000);
            for (int i = 0; i < 20 && w != kIOReturnSuccess; i++) {
                w = smc_write_key(mode_key_for(fan), &one, 1);
                if (w != kIOReturnSuccess) usleep(100000);
            }
        }
    }
    if (w != kIOReturnSuccess) return -1;

    snprintf(k, 5, "F%dTg", fan);
    float le = rpm;
    if (smc_write_key(k, &le, 4) != kIOReturnSuccess) return -2;
    return 0;
}

static int set_fan_auto(int fan) {
    unsigned char zero = 0;
    return smc_write_key(mode_key_for(fan), &zero, 1) == kIOReturnSuccess ? 0 : -1;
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

    if (strcmp(cmd, "version") == 0 || strcmp(cmd, "--version") == 0) {
        printf("fanctl 3\n");
        return 0;
    }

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
            smc_read_key(mode_key_for(i), &md);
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
        int n = fan_count();
        int failed = 0;
        for (int i = 0; i < n; i++) {
            int rc = set_fan_manual(i, rpm);
            if (rc != 0) {
                fprintf(stderr, "fan%d: set manual failed (%d)%s\n", i, rc,
                        rc == -1 ? " (权限或固件拒绝)" : "");
                failed++;
            } else {
                printf("fan%d target=%.0f rpm key=%s\n", i, rpm, mode_key_for(i));
            }
        }
        if (failed == n) return 2;

        if (strcmp(cmd, "test") == 0) {
            int sec = (argc >= 4) ? atoi(argv[3]) : 4;
            sleep(sec);
            for (int i = 0; i < n; i++) {
                char k[5]; SMCVal_t ac;
                snprintf(k, 5, "F%dAc", i);
                smc_read_key(k, &ac);
                printf("fan%d actual=%.0f\n", i, val_to_float(&ac));
            }
            for (int i = 0; i < n; i++) set_fan_auto(i);
            usleep(1500000);
            for (int i = 0; i < n; i++) {
                SMCVal_t md;
                smc_read_key(mode_key_for(i), &md);
                printf("fan%d final_mode=%s\n", i, val_to_float(&md) == 1 ? "manual" : "auto");
            }
            fflush(stdout);
        }
        return 0;
    }

    if (strcmp(cmd, "auto") == 0) {
        int n = fan_count();
        int bad = 0;
        for (int i = 0; i < n; i++) if (set_fan_auto(i) != 0) bad++;
        usleep(1500000);
        for (int i = 0; i < n; i++) {
            SMCVal_t md;
            smc_read_key(mode_key_for(i), &md);
            float m = val_to_float(&md);
            printf("fan%d mode=%s key=%s\n", i, m == 1 ? "manual" : "auto", mode_key_for(i));
            if (m == 1) bad++;
        }
        return bad ? 4 : 0;
    }

    if (strcmp(cmd, "auto-fast") == 0) {
        int n = fan_count();
        int bad = 0;
        for (int i = 0; i < n; i++) if (set_fan_auto(i) != 0) bad++;
        return bad ? 2 : 0;
    }

    if (strcmp(cmd, "selftest") == 0) {
        int n = fan_count();
        int pass = n >= 1;
        printf("fanctl 3 selftest\n");
        printf("fans=%d\n", n);
        for (int i = 0; i < n; i++) {
            SMCVal_t ac, mn, mx, tg, md;
            char k[5];
            snprintf(k, 5, "F%dAc", i); smc_read_key(k, &ac);
            snprintf(k, 5, "F%dMn", i); smc_read_key(k, &mn);
            snprintf(k, 5, "F%dMx", i); smc_read_key(k, &mx);
            snprintf(k, 5, "F%dTg", i); smc_read_key(k, &tg);
            const char *mk = mode_key_for(i);
            smc_read_key(mk, &md);
            int ok = (mk[0] == 'F') && val_to_float(&ac) >= 0 && val_to_float(&mx) > 0;
            if (!ok) pass = 0;
            printf("fan%d %s key=%s rpm=%.0f range=%.0f-%.0f target=%.0f mode=%s\n",
                   i, ok ? "PASS" : "FAIL", mk, val_to_float(&ac), val_to_float(&mn),
                   val_to_float(&mx), val_to_float(&tg),
                   val_to_float(&md) == 1 ? "manual" : "auto");
        }
        printf("mode_key_order=lowercase-first (M5=F0md, M1/M4=F0Md)\n");
        printf("RESULT: %s\n", pass ? "PASS" : "FAIL");
        return pass ? 0 : 1;
    }

    if (strcmp(cmd, "doctor") == 0) {
        int n = fan_count();
        printf("fanctl 3 doctor\n");
        printf("fans=%d\n", n);
        for (int i = 0; i < n; i++) {
            char k[5]; SMCVal_t ac, mn, mx, tg, md;
            snprintf(k, 5, "F%dAc", i); smc_read_key(k, &ac);
            snprintf(k, 5, "F%dMn", i); smc_read_key(k, &mn);
            snprintf(k, 5, "F%dMx", i); smc_read_key(k, &mx);
            snprintf(k, 5, "F%dTg", i); smc_read_key(k, &tg);
            smc_read_key(mode_key_for(i), &md);
            printf("fan%d rpm=%.0f min=%.0f max=%.0f target=%.0f mode=%s key=%s ftst=%s\n",
                   i, val_to_float(&ac), val_to_float(&mn), val_to_float(&mx),
                   val_to_float(&tg),
                   val_to_float(&md) == 1 ? "manual" : "auto",
                   mode_key_for(i),
                   ftst_available() ? "yes" : "no");
        }
        return 0;
    }

    if (strcmp(cmd, "sensors") == 0) {
        int n = smc_key_count();
        printf("keys=%d\n", n);
        for (int i = 0; i < n; i++) {
            char key[5];
            if (smc_key_at(i, key) != 0) continue;
            if (key[0] != 'T') continue;
            SMCVal_t v;
            if (smc_read_key(key, &v) != kIOReturnSuccess) continue;
            float f = smc_val_float(&v);
            if (f > -900.0f && f > 0.0f && f < 150.0f)
                printf("%s %.1f\n", key, f);
        }
        return 0;
    }

    fprintf(stderr, "unknown command\n");
    return 64;
}
