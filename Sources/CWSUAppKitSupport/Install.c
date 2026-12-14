// Install.c: what WSUAppKit sets up in the layers below it when a program
// links it, before `main`.
//
// The path conversions below AppKit (WSUDarwin's PathForm.swift) answer for
// a Mac's applications through a resolver that only AppKit can provide, since
// it knows the platform's programs and their bundles. A path may be
// converted before app code touches AppKit, so the resolver is set here, as
// the bridge platform makes itself the default (CWSUBridge's Support.c).
// This initializer hands over to the Swift side (Runtime/MacApplications.swift).
#include "CWSUAppKitSupport.h"

extern void wsu_appkit_install(void);

__attribute__((constructor)) static void install_appkit(void)
{
    wsu_appkit_install();
}
