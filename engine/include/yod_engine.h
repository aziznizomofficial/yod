// Yod: C interface to Anki's Rust engine. GNU AGPL, version 3 or later.
#pragma once
#include <stddef.h>
#include <stdint.h>

typedef struct YodBackend YodBackend;

typedef struct {
    uint8_t *data;
    size_t len;
    size_t cap;
    int32_t status; // 0 = response, 1 = anki.backend.BackendError
} YodBuffer;

YodBackend *yod_backend_open(const uint8_t *data, size_t len);
void yod_backend_close(YodBackend *backend);
YodBuffer yod_backend_run(const YodBackend *backend, uint32_t service, uint32_t method,
                          const uint8_t *data, size_t len);
void yod_buffer_free(YodBuffer buffer);
