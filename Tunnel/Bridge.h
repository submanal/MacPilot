char *MacPilotRoute(const char *directory, const char *host);
#ifdef __APPLE__
#include <TargetConditionals.h>
#if TARGET_OS_OSX
char *MacPilotHostStatus(const char *directory);
int MacPilotForward(int port);
#endif
#endif
