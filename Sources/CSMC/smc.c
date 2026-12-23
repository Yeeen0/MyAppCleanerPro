#include "smc.h"
#include <string.h>
#include <mach/mach.h>

#define KERNEL_INDEX_SMC      2
#define SMC_CMD_READ_BYTES    5
#define SMC_CMD_WRITE_BYTES   6
#define SMC_CMD_READ_KEYINFO  9

typedef struct {
    char     major;
    char     minor;
    char     build;
    char     reserved;
    uint16_t release;
} SMCKeyData_vers_t;

typedef struct {
    uint16_t version;
    uint16_t length;
    uint32_t cpuPLimit;
    uint32_t gpuPLimit;
    uint32_t memPLimit;
} SMCKeyData_pLimitData_t;

typedef struct {
    uint32_t dataSize;
    uint32_t dataType;
    uint8_t  dataAttributes;
} SMCKeyData_keyInfo_t;

typedef uint8_t SMCBytes_t[32];

typedef struct {
    uint32_t                key;
    SMCKeyData_vers_t       vers;
    SMCKeyData_pLimitData_t pLimitData;
    SMCKeyData_keyInfo_t    keyInfo;
    uint8_t                 result;
    uint8_t                 status;
    uint8_t                 data8;
    uint32_t                data32;
    SMCBytes_t              bytes;
} SMCKeyData_t;

_Static_assert(sizeof(SMCKeyData_t) == 80, "SMCKeyData_t must be exactly 80 bytes");

static uint32_t smc_str_to_uint32(const char key[5]) {
    return ((uint32_t)(uint8_t)key[0] << 24) |
           ((uint32_t)(uint8_t)key[1] << 16) |
           ((uint32_t)(uint8_t)key[2] << 8)  |
           ((uint32_t)(uint8_t)key[3]);
}

static void smc_uint32_to_str(uint32_t value, char out[5]) {
    out[0] = (char)((value >> 24) & 0xFF);
    out[1] = (char)((value >> 16) & 0xFF);
    out[2] = (char)((value >> 8)  & 0xFF);
    out[3] = (char)(value & 0xFF);
    out[4] = '\0';
}

kern_return_t smc_open(io_connect_t *conn) {
    if (!conn) {
        return kIOReturnBadArgument;
    }
    *conn = 0;

    CFMutableDictionaryRef matching = IOServiceMatching("AppleSMC");
    if (!matching) {
        return kIOReturnNoMemory;
    }

    io_service_t service = IOServiceGetMatchingService(kIOMainPortDefault, matching);
    if (!service) {
        return kIOReturnNotFound;
    }

    kern_return_t kr = IOServiceOpen(service, mach_task_self(), 0, conn);
    IOObjectRelease(service);
    return kr;
}

kern_return_t smc_close(io_connect_t conn) {
    if (!conn) {
        return kIOReturnSuccess;
    }
    return IOServiceClose(conn);
}

static kern_return_t smc_call(io_connect_t conn, SMCKeyData_t *input, SMCKeyData_t *output) {
    size_t inputSize = sizeof(SMCKeyData_t);
    size_t outputSize = sizeof(SMCKeyData_t);
    return IOConnectCallStructMethod(
        conn,
        KERNEL_INDEX_SMC,
        input,
        inputSize,
        output,
        &outputSize
    );
}

int smc_read_key(io_connect_t conn, const char key[5], SMCReadResult *out) {
    if (!out || !key || strlen(key) != 4) {
        return -1;
    }
    memset(out, 0, sizeof(SMCReadResult));

    SMCKeyData_t input;
    SMCKeyData_t output;
    memset(&input, 0, sizeof(input));
    memset(&output, 0, sizeof(output));

    input.key = smc_str_to_uint32(key);
    input.data8 = SMC_CMD_READ_KEYINFO;

    kern_return_t kr = smc_call(conn, &input, &output);
    out->kernReturn = kr;
    out->smcResult = output.result;
    if (kr != kIOReturnSuccess || output.result != 0) {
        return -2;
    }

    uint32_t dataSize = output.keyInfo.dataSize;
    if (dataSize > 32) {
        dataSize = 32;
    }
    out->dataSize = dataSize;
    out->dataAttributes = output.keyInfo.dataAttributes;
    smc_uint32_to_str(output.keyInfo.dataType, out->dataType);

    if (dataSize == 0) {
        return 0;
    }

    memset(&output, 0, sizeof(output));
    input.keyInfo.dataSize = dataSize;
    input.data8 = SMC_CMD_READ_BYTES;

    kr = smc_call(conn, &input, &output);
    out->kernReturn = kr;
    out->smcResult = output.result;
    if (kr != kIOReturnSuccess || output.result != 0) {
        return -3;
    }

    memcpy(out->bytes, output.bytes, dataSize);
    return 0;
}

int smc_write_key(
    io_connect_t conn,
    const char key[5],
    const uint8_t *bytes,
    uint32_t length,
    int32_t *out_kr,
    uint8_t *out_smc_res
) {
    if (out_kr) *out_kr = 0;
    if (out_smc_res) *out_smc_res = 0;
    if (!key || strlen(key) != 4 || !bytes || length == 0 || length > 32) {
        if (out_kr) *out_kr = kIOReturnBadArgument;
        return -1;
    }

    SMCKeyData_t input;
    SMCKeyData_t output;
    memset(&input, 0, sizeof(input));
    memset(&output, 0, sizeof(output));

    input.key = smc_str_to_uint32(key);
    input.data8 = SMC_CMD_READ_KEYINFO;

    kern_return_t kr = smc_call(conn, &input, &output);
    if (out_kr) *out_kr = kr;
    if (out_smc_res) *out_smc_res = output.result;
    if (kr != kIOReturnSuccess || output.result != 0) {
        return -2;
    }

    if (output.keyInfo.dataSize != length) {
        if (out_kr) *out_kr = kIOReturnBadArgument;
        return -3;
    }

    memset(&output, 0, sizeof(output));
    input.keyInfo.dataSize = length;
    input.data8 = SMC_CMD_WRITE_BYTES;
    memcpy(input.bytes, bytes, length);

    kr = smc_call(conn, &input, &output);
    if (out_kr) *out_kr = kr;
    if (out_smc_res) *out_smc_res = output.result;
    if (kr != kIOReturnSuccess || output.result != 0) {
        return -4;
    }

    return 0;
}
