// Support.c: what the generated table needs, and the bridge platform's
// installation when a program links it.
#include "CWSUBridge.h"

#include <stdio.h>
#include <stdlib.h>

static void (*missing_function_handler)(const char *name) = 0;

void WSUBridgeSetMissingFunctionHandler(void (*handler)(const char *name))
{
    missing_function_handler = handler;
}

void WSUBridgeReportMissingFunction(const char *name)
{
    if (missing_function_handler) missing_function_handler(name);
    fprintf(stderr, "WinSwiftUI: %s is not implemented: the loaded WSUBridge.dll does not export it\n", name);
    fflush(stderr);
    abort();
}

// An app's adapter links WSUBridgePlatform and calls nothing in it: linking it
// is what makes the bridge the default platform. This initializer runs before
// `main` and hands over to the Swift side (BridgePlatform.swift), which sets
// `Platform.makeDefault`. Nothing is loaded until the platform is first used.
extern void wsu_bridge_platform_install(void);

__attribute__((constructor)) static void install_bridge_platform(void)
{
    wsu_bridge_platform_install();
}
