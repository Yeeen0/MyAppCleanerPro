#ifndef APPCLEANERPRO_SMC_H
#define APPCLEANERPRO_SMC_H

#include <stdint.h>
#include <IOKit/IOKitLib.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    int32_t kernReturn;
    uint8_t smcResult;
    uint32_t dataSize;
    char dataType[5];
    uint8_t dataAttributes;
    uint8_t bytes[32];
} SMCReadResult;

kern_return_t smc_open(io_connect_t *conn);
kern_return_t smc_close(io_connect_t conn);

int smc_read_key(io_connect_t conn, const char key[5], SMCReadResult *out);

int smc_write_key(
    io_connect_t conn,
    const char key[5],
    const uint8_t *bytes,
    uint32_t length,
    int32_t *out_kr,
    uint8_t *out_smc_res
);

#ifdef __cplusplus
}
#endif

#endif /* APPCLEANERPRO_SMC_H */
