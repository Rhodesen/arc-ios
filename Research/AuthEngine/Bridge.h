#include <stdint.h>
char *arca_run(const char *, void (*)(int32_t));
void arca_cancel(void);
int32_t arca_code(const char *);
void arca_free(char *);
