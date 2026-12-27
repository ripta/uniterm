// Turns AppKit's window animations off in the package test process.
//
// AppKit runs a window's open and close animation on a dispatch thread and blocks it until the
// animation ends. In the tests, some of those animations never end. Each one keeps its thread, and
// once all of them are held, the next test that needs one waits until it fails.
//
// The argument domain outranks every saved setting, and it lives only in this process. So no
// setting on the machine turns the animations back on, and no other app sees the change.
//
// It is linked into the package's one test bundle, so it covers every test target.

#import <Foundation/Foundation.h>

__attribute__((constructor)) static void turn_window_animations_off(void) {
  @autoreleasepool {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSMutableDictionary *arguments =
        [[defaults volatileDomainForName:NSArgumentDomain] mutableCopy] ?: [NSMutableDictionary new];

    arguments[@"NSAutomaticWindowAnimationsEnabled"] = @NO;

    [defaults removeVolatileDomainForName:NSArgumentDomain];
    [defaults setVolatileDomain:arguments forName:NSArgumentDomain];
  }
}
