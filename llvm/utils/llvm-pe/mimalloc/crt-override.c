// The static CRT's heap entry points, routed to mimalloc (llvm-pe experiment): the same set LLVM's rpmalloc override
// defines (llvm/lib/Support/rpmalloc/malloc.c), so the CRT's own heap objects are not linked. The C++ operators of the
// static CRT call malloc and free.
#include <stddef.h>
#include "mimalloc.h"

// mimalloc asks for large OS pages through advapi32.
#pragma comment(lib, "advapi32.lib")

__declspec(restrict) void *malloc(size_t size) { return mi_malloc(size); }
__declspec(restrict) void *calloc(size_t count, size_t size) { return mi_calloc(count, size); }
__declspec(restrict) void *realloc(void *pointer, size_t size) { return mi_realloc(pointer, size); }
void free(void *pointer) { mi_free(pointer); }
__declspec(restrict) void *_malloc_base(size_t size) { return mi_malloc(size); }
__declspec(restrict) void *_calloc_base(size_t count, size_t size) { return mi_calloc(count, size); }
__declspec(restrict) void *_realloc_base(void *pointer, size_t size) { return mi_realloc(pointer, size); }
void _free_base(void *pointer) { mi_free(pointer); }
size_t _msize(void *pointer) { return mi_usable_size(pointer); }
size_t _msize_base(void *pointer) { return mi_usable_size(pointer); }
