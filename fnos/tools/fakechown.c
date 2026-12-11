#include <sys/types.h>
int chown(const char *p, uid_t o, gid_t g) { (void)p; (void)o; (void)g; return 0; }
int lchown(const char *p, uid_t o, gid_t g) { (void)p; (void)o; (void)g; return 0; }
int fchown(int fd, uid_t o, gid_t g) { (void)fd; (void)o; (void)g; return 0; }
int fchownat(int d, const char *p, uid_t o, gid_t g, int f) { (void)d; (void)p; (void)o; (void)g; (void)f; return 0; }
