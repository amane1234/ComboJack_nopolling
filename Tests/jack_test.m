// Records the verbs sent to a fake codec and checks plug, unplug and wake behaviour.
// Run from the repository root: Tests/run.sh
#import <Foundation/Foundation.h>
#include <CoreAudio/CoreAudio.h>
#include <IOKit/IOKitLib.h>
#include <IOKit/IOMessage.h>
#include <IOKit/pwr_mgt/IOPMLib.h>

static uint32_t jack;            // what the pin sense reads
static NSMutableString *verbs;   // what was written to the codec
static int dialogs, cancels;

static kern_return_t fakeCall(mach_port_t c, uint32_t sel, const uint64_t *in, uint32_t n, uint64_t *out, uint32_t *count)
{
    if (in[1] == 0x0f09) { *out = jack; return 0; }
    [verbs appendFormat:@"%llx:%llx:%llx ", in[0], in[1], in[2]];
    *out = 0;
    return 0;
}
static CFUserNotificationRef fakeCreate(CFAllocatorRef a, CFTimeInterval t, CFOptionFlags f, SInt32 *e, CFDictionaryRef d)
{
    dialogs++;
    return (CFUserNotificationRef)CFRetain(CFSTR("dialog"));
}
static CFRunLoopSourceRef fakeSource(CFAllocatorRef a, CFUserNotificationRef n, CFUserNotificationCallBack cb, CFIndex o)
{
    CFRunLoopSourceContext context = {0};
    return CFRunLoopSourceCreate(NULL, 0, &context);
}
static SInt32 fakeCancel(CFUserNotificationRef n) { cancels++; return 0; }

#define IOConnectCallScalarMethod fakeCall
#define CFUserNotificationCreate fakeCreate
#define CFUserNotificationCreateRunLoopSource fakeSource
#define CFUserNotificationCancel fakeCancel
#define main combojack_main
#include "../Combo Jack/hda-verb.m"
#undef main

static int failures;
#define CHECK(x) do { if (!(x)) { failures++; printf("FAIL line %d: %s\n", __LINE__, #x); } } while (0)

static NSString *recorded(void (^run)(void))
{
    verbs = [NSMutableString string];
    run();
    return [verbs copy];
}

int main(void)
{
    @autoreleasepool {
        const long codecs[] = { 0x10ec0236, 0x10ec0255, 0x10ec0256, 0x10ec0289, 0x10ec0295 };
        for (int i = 0; i < 5; i++) {
            codecID = codecs[i];
            CHECK(supported(codecID));
            printf("%lx init %s\n", codecID, recorded(^{ alcInit(); }).UTF8String);
            printf("%lx headphones %s\n", codecID, recorded(^{ headphones(); }).UTF8String);
            printf("%lx headset %s\n", codecID, recorded(^{ headset(); }).UTF8String);
            printf("%lx unplugged %s\n", codecID, recorded(^{ unplugged(); }).UTF8String);
        }
        CHECK(!supported(0x10ec0298));

        codecID = 0x10ec0236;
        checkTimer = CFRunLoopTimerCreateWithHandler(NULL, DBL_MAX, DBL_MAX, 0, 0, ^(CFRunLoopTimerRef t) {});
        if (!userLoggedIn()) {
            printf("skipping jack flow: nobody is logged in\n");
            return failures != 0;
        }
        verbs = [NSMutableString string];

        jack = 0x80000000; checkJack();                 // plug: ask once
        checkJack();
        CHECK(dialogs == 1 && dialog);
        jack = 0; checkJack();                          // pulled out: dialog closes, codec reset
        CHECK(cancels == 1 && !dialog && !plugged);

        jack = 0x80000000; checkJack();
        answered(dialog, kCFUserNotificationOtherResponse);
        CHECK(previous == kHeadset && !dialog);

        woke = true;                                    // still plugged after sleep: restore, do not ask
        NSString *restored = recorded(^{ checkJack(); });
        CHECK(dialogs == 2 && plugged && [restored containsString:@"20:4:d689"]);

        jack = 0; woke = true; checkJack();             // pulled out while asleep
        CHECK(!plugged && previous == kNone);

        jack = 0x80000000; checkJack();                 // answer arrives after the plug is gone
        jack = 0;
        CHECK(recorded(^{ answered(dialog, kCFUserNotificationDefaultResponse); }).length == 0);

        jack = (uint32_t)-1; bool before = plugged; checkJack();   // codec not ready
        CHECK(plugged == before);

        sleeping = true; jack = 0x80000000; int asked = dialogs; checkJack();
        CHECK(dialogs == asked);
    }
    printf(failures ? "%d checks failed\n" : "all checks passed\n", failures);
    return failures != 0;
}
