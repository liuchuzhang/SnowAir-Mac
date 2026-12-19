#pragma once
#include <stddef.h>
#include <stdbool.h>
#ifdef __cplusplus
extern "C" {
#endif
void *snowDeckCreate(void);
void snowDeckDestroy(void *deck);
void snowDeckAdd(void *deck, const unsigned char *data, size_t length, int width, int height);
bool snowDeckSave(void *deck, const char *path);
#ifdef __cplusplus
}
#endif
