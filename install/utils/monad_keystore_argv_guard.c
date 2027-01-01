#define _GNU_SOURCE
#include <dlfcn.h>
#include <stdlib.h>
#include <string.h>

typedef int (*libc_start_main_fn)(int (*)(int, char **, char **), int, char **,
    void (*)(void), void (*)(void), void (*)(void), void *);

int __libc_start_main(int (*main)(int, char **, char **), int argc,
                      char **ubp_av, void (*init)(void), void (*fini)(void),
                      void (*rtld_fini)(void), void *stack_end)
{
    static libc_start_main_fn real;
    if (!real) {
        real = (libc_start_main_fn)dlsym(RTLD_NEXT, "__libc_start_main");
    }
    const char *secret = getenv("MONAD_KEYSTORE_PASSWORD");
    const char *marker = getenv("MONAD_KEYSTORE_PASSWORD_MARKER");
    if (real && secret && marker) {
        static char secret_copy[512];
        size_t len = strlen(secret);
        if (len < sizeof(secret_copy)) {
            memcpy(secret_copy, secret, len + 1);
            for (int i = 1; i < argc; i++) {
                if (ubp_av[i] && strcmp(ubp_av[i], marker) == 0) {
                    ubp_av[i] = secret_copy;
                    break;
                }
            }
        }
    }
    return real(main, argc, ubp_av, init, fini, rtld_fini, stack_end);
}
