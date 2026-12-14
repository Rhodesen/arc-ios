#include <stdint.h>
#include <stdbool.h>
#include <stddef.h>
int32_t arca_probe(const uint8_t *, size_t, uint32_t, uint16_t, void *,
                   bool (*)(void *, int32_t));
