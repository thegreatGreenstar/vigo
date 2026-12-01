/* A signed, sandboxed launcher.
 *
 * App Sandbox is applied at exec from the signature of this binary.  It execs
 * the command it is given, and the child inherits the sandbox.  That is the
 * whole program: the profiles live in the entitlements, and the work lives in
 * Python and OpenCode.
 */
#include <stdio.h>
#include <unistd.h>

int main(int argc, char **argv) {
    if (argc < 2) {
        fprintf(stderr, "usage: launch command [args...]\n");
        return 2;
    }
    execv(argv[1], &argv[1]);
    perror("launch: execv");
    return 1;
}
