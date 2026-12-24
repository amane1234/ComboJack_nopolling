/*
 * Accessing HD-audio verbs via hwdep interface
 * Version 0.3
 *
 * Copyright (c) 2008 Takashi Iwai <tiwai@suse.de>
 *
 * Licensed under GPL v2 or later.
 */

//
// Based on alc-verb from AppleALC
//
// Conceptually derived from ALCPlugFix:
// https://github.com/goodwin/ALCPlugFix
//
// values come from https://github.com/torvalds/linux/blob/master/sound/pci/hda/patch_realtek.c

#import <Foundation/Foundation.h>
#include <CoreAudio/CoreAudio.h>
#include <IOKit/IOKitLib.h>
#include <IOKit/IOMessage.h>
#include <IOKit/pwr_mgt/IOPMLib.h>
#include <fcntl.h>
#include <signal.h>
#include <sys/stat.h>

#include "hda-verb.h"

// Everything below runs on the main run loop: no threads, no locks.
typedef enum { kNone, kHeadphones, kHeadset } Choice;

static io_service_t AppleAlcUserClientIOService;
static io_connect_t DataConnection;
static io_connect_t rootPort;
static const uint32_t connectiontype = 0;
static long codecID = 0;
static bool plugged = false;
static bool woke = false;
static bool sleeping = false;
static Choice previous = kNone; // the last answer, restored after sleep
static CFUserNotificationRef dialog = NULL;
static CFRunLoopSourceRef dialogSource = NULL;
static CFRunLoopTimerRef checkTimer = NULL;

//
// Open connection to IOService
//

static uint32_t OpenServiceConnection(void)
{
    //
    // Having a kernel-side server (AppleAlc) and a user-side client (alc-verb) is really the only way to ensure that hda-
    // verb won't break when IOAudioFamily changes. This 2-component solution is necessary because we can't compile kernel
    // libraries into user-space programs on macOS and expect them to work generically.
    //
    // Additionally, if this program were made as a single executable that accessed device memory regions directly, it would
    // only be guaranteed to work for one machine on one BIOS version since memory regions change depending on hardware
    // configurations. This is why Raspberry Pis, STM32s, and other embedded platforms are nice to program on: They don't
    // change much between versions so programs can be made extremely lightweight. Linux also does a pretty good job
    // achieving a similar situation, since everything (devices, buses, etc.) on Linux is represented by an easily
    // accessible file (just look at how simple the hda-verb program in alsa-tools is! All it uses is ioctl).
    //
    
    CFMutableDictionaryRef appleAlcDict = IOServiceMatching(kALCUserClientProvider);
    
    // Use IOServiceGetMatchingService since we can reasonably expect "AppleAlc" is the only IORegistryEntry of its kind.
    // Otherwise IOServiceGetMatchingServices with an iterating algorithm must be used to find the kernel extension.
    
    AppleAlcUserClientIOService = IOServiceGetMatchingService(kIOMasterPortDefault, appleAlcDict);
    
    // Hopefully the kernel extension loaded properly so it can be found.
    if (!AppleAlcUserClientIOService)
    {
        fprintf(stderr, "Could not locate AppleAlc kext. Ensure it is loaded and alcverbs=1 in bootargs; verbs cannot be sent otherwise.\n");
        return -1;
    }
    
    // Connect to the IOService object
    // Note: kern_return_t is just an int
    kern_return_t kernel_return_status = IOServiceOpen(AppleAlcUserClientIOService, mach_task_self(), connectiontype, &DataConnection);
    
    if (kernel_return_status != kIOReturnSuccess)
    {
        fprintf(stderr, "Failed to open AppleALC IOService: %08x.\n", kernel_return_status);
        return -1;
    }
    
    return kernel_return_status; // 0 if successful
}

static uint32_t AlcVerbCommand(uint16_t nid, uint16_t verb,uint16_t param)
{
    //
    // Call the function ultimately responsible for sending commands in the kernel extension. That function will return the
    // response we also want.
    // https://lists.apple.com/archives/darwin-drivers/2008/Mar/msg00007.html
    //
    
    uint32_t inputCount = 3; // Number of input arguments
    uint32_t outputCount = 1; // Number of elements in output
    uint64_t input[inputCount]; // Array of input scalars
    uint64_t output; // Array of output scalars
    
    input[0] = nid;
    
    if (verb & 0xff){
        input[1] = verb;
    } else {
        input[1] = verb >> 8;
    }
    
    input[2] = param;
    
    // IOConnectCallScalarMethod was introduced in Mac OS X 10.5
    
    kern_return_t kernel_return_status = IOConnectCallScalarMethod(DataConnection, connectiontype, input, inputCount, &output, &outputCount);
    
    if (kernel_return_status != kIOReturnSuccess)
    {
        fprintf(stderr, "Error sending command.\n");
        return -1;
    }
    
    // Return command response
    return (uint32_t)output;
}


//
// Codec settings
//

static void coef(uint16_t index, uint16_t value)
{
    AlcVerbCommand(0x20, AC_VERB_SET_COEF_INDEX, index);
    AlcVerbCommand(0x20, AC_VERB_SET_PROC_COEF, value);
}

static void pin(uint16_t nid, uint16_t value)
{
    AlcVerbCommand(nid, AC_VERB_SET_PIN_WIDGET_CONTROL, value);
}

static bool supported(long codec)
{
    return codec == 0x10ec0236 || codec == 0x10ec0255 || codec == 0x10ec0256 ||
           codec == 0x10ec0289 || codec == 0x10ec0295;
}

// Codec fixup, invoked at boot and wake
static void alcInit(void)
{
    NSLog(@"Init codec.");
    pin(0x19, 0x24);
    AlcVerbCommand(0x21, AC_VERB_SET_UNSOLICITED_ENABLE, 0x83);
}

static void unplugged(void)
{
    NSLog(@"Jack status: unplugged.");
    previous = kNone;
    pin(0x12, 0x20);
    pin(0x14, 0x40);
    pin(0x19, 0x02);
    pin(0x21, 0x00);
    coef(0x45, codecID == 0x10ec0289 || codecID == 0x10ec0295 ? 0xD289 : 0xD089);
}

static void headphones(void)
{
    NSLog(@"Jack status: headphones.");
    previous = kHeadphones;
    if (codecID == 0x10ec0255) {
        // Fix for Dell ALC3234/ALC255: headphone-only (no mic)
        // Coeff 0x06 = 0x6100 (bit2=0, disable mic sensing)
        // Coeff 0x45 = 0xD489, Coeff 0x46 = 0x0074 (from real dump)
        coef(0x06, 0x6100);
        coef(0x45, 0xD489);
        coef(0x46, 0x0074);
    } else {
        coef(0x45, codecID == 0x10ec0289 || codecID == 0x10ec0295 ? 0xC689 : 0xC489);
    }
    pin(0x19, 0x24);
}

static void headset(void)
{
    NSLog(@"Jack status: headset.");
    previous = kHeadset;
    pin(0x19, 0x24); // headset mic pin: IN + VREF_80 to power the mic
    if (codecID == 0x10ec0255) {
        // Fix for Dell ALC3234/ALC255 (subsystem 0x1028085c), from real Linux codec dumps:
        // Coeff 0x06 bit2=1 enables CTIA headset mic sensing, 0x45 is headset mode,
        // and without Coeff 0x46 the mic input path stays disabled
        coef(0x06, 0x6104);
        coef(0x45, 0xD489);
        coef(0x46, 0x0074);
    } else {
        coef(0x45, 0xD689);
    }
}

//
// Pop-up menu
//

// -1 means the codec is not ready
static uint32_t pinSense(void)
{
    return AlcVerbCommand(0x21, AC_VERB_GET_PIN_SENSE, 0x00);
}

static void closeDialog(void)
{
    if (!dialog)
        return;
    CFRunLoopSourceInvalidate(dialogSource);
    CFRelease(dialogSource);
    CFUserNotificationCancel(dialog);
    CFRelease(dialog);
    dialog = NULL;
}

static void answered(CFUserNotificationRef notification, CFOptionFlags response)
{
    closeDialog();
    uint32_t sense = pinSense();
    if (sense != (uint32_t)-1 && !(sense & 0x80000000)) // pulled out while the dialog was up
        return;
    switch (response & 3) // the higher bits are flags
    {
        case kCFUserNotificationDefaultResponse:
            headphones();
            break;
        case kCFUserNotificationOtherResponse:
            headset();
            break;
        default:
            NSLog(@"Cancelled."); // keep the current settings
            break;
    }
}

static void showDialog(void)
{
    closeDialog();
    NSMutableDictionary *text = [@{
        (id)kCFUserNotificationAlertHeaderKey: @"Combo Jack Notification",
        (id)kCFUserNotificationAlertMessageKey: @"What did you just plug in? (Press ESC to cancel)",
        (id)kCFUserNotificationDefaultButtonTitleKey: @"Headphones",
        (id)kCFUserNotificationAlternateButtonTitleKey: @"Cancel",
        (id)kCFUserNotificationOtherButtonTitleKey: @"Headset",
    } mutableCopy];
    NSURL *icon = [NSURL fileURLWithPath:@"/usr/local/share/ComboJack/Headphone.icns"];
    if ([icon checkResourceIsReachableAndReturnError:NULL])
        text[(id)kCFUserNotificationIconURLKey] = icon;

    SInt32 error = 0;
    dialog = CFUserNotificationCreate(NULL, 0, kCFUserNotificationNoteAlertLevel, &error, (__bridge CFDictionaryRef)text);
    if (!dialog) {
        NSLog(@"Could not show the dialog: %d", error);
        return;
    }
    dialogSource = CFUserNotificationCreateRunLoopSource(NULL, dialog, answered, 0);
    CFRunLoopAddSource(CFRunLoopGetCurrent(), dialogSource, kCFRunLoopCommonModes);
}

//
// Jack state
//

// (Re)arms the one-shot check, so a burst of events leads to a single one
static void scheduleCheck(CFTimeInterval delay)
{
    CFRunLoopTimerSetNextFireDate(checkTimer, CFAbsoluteTimeGetCurrent() + delay);
}

static bool userLoggedIn(void)
{
    struct stat console;
    return stat("/dev/console", &console) == 0 && console.st_uid != 0;
}

static void checkJack(void)
{
    if (sleeping)
        return;
    uint32_t sense = pinSense();
    if (sense == (uint32_t)-1) {
        scheduleCheck(0.5);
        return;
    }
    bool now = (sense & 0x80000000) != 0;

    if (woke) { // the codec was reset
        woke = false;
        alcInit();
        if (now && previous != kNone) { // restore the earlier choice without asking
            previous == kHeadset ? headset() : headphones();
            plugged = true;
            return;
        }
        if (now)
            plugged = false; // ask again
    }

    if (now && !plugged) {
        if (!userLoggedIn()) {
            scheduleCheck(1);
            return;
        }
        showDialog();
    } else if (!now && plugged) {
        closeDialog();
        unplugged();
    }
    plugged = now;
}

//
// Jack events: AppleHDA switches the output source on plug/unplug, so wait for CoreAudio instead of polling
//

static OSStatus jackChanged(AudioObjectID object, UInt32 count, const AudioObjectPropertyAddress *addresses, void *data);

// Safe to call again: the old listener is removed first
static void listen(AudioObjectID object, AudioObjectPropertySelector selector, AudioObjectPropertyScope scope)
{
    AudioObjectPropertyAddress address = { selector, scope, kAudioObjectPropertyElementMaster };
    AudioObjectRemovePropertyListener(object, &address, jackChanged, NULL);
    if (AudioObjectHasProperty(object, &address) &&
        AudioObjectAddPropertyListener(object, &address, jackChanged, NULL) != noErr)
        NSLog(@"Could not watch audio object %u.", object);
}

static void watchDevices(void)
{
    AudioObjectPropertyAddress address = { kAudioHardwarePropertyDevices, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMaster };
    AudioObjectID devices[64];
    UInt32 size = sizeof(devices);
    if (AudioObjectGetPropertyData(kAudioObjectSystemObject, &address, 0, NULL, &size, devices) != noErr)
        return;
    for (UInt32 i = 0; i < size / sizeof(*devices); i++)
    {
        listen(devices[i], kAudioDevicePropertyDataSource, kAudioDevicePropertyScopeOutput);
        listen(devices[i], kAudioDevicePropertyJackIsConnected, kAudioDevicePropertyScopeOutput);
    }
}

// Called on CoreAudio's thread: hand over to the main queue
static OSStatus jackChanged(AudioObjectID object, UInt32 count, const AudioObjectPropertyAddress *addresses, void *data)
{
    dispatch_async(dispatch_get_main_queue(), ^{
        if (object == kAudioObjectSystemObject) // device list changed, e.g. built-in audio appeared after boot
            watchDevices();
        scheduleCheck(0.5); // let the pin sense settle
    });
    return noErr;
}

//
// Sleep/wake
//

static void powerChanged(void *refCon, io_service_t service, natural_t messageType, void *messageArgument)
{
    switch (messageType)
    {
        case kIOMessageCanSystemSleep:
            IOAllowPowerChange(rootPort, (long)messageArgument);
            break;
        case kIOMessageSystemWillSleep:
            sleeping = true;
            closeDialog();
            IOAllowPowerChange(rootPort, (long)messageArgument);
            break;
        case kIOMessageSystemHasPoweredOn:
            sleeping = false;
            woke = true;
            scheduleCheck(0.5);
            break;
        default:
            break;
    }
}

//
// Main
//

int main(void)
{
    @autoreleasepool {
        NSLog(@"Starting jack watcher.");
        // Allow only one instance; the lock goes away with the process
        if (open("/var/run/ComboJack.lock", O_CREAT | O_EXLOCK | O_NONBLOCK, 0644) < 0 && errno == EWOULDBLOCK) {
            NSLog(@"Another instance is already running.");
            return 0;
        }

        while (OpenServiceConnection() != kIOReturnSuccess) {
            NSLog(@"Retrying the IOService connection in 1 second...");
            sleep(1);
        }

        codecID = AlcVerbCommand(0x00, AC_VERB_PARAMETERS, AC_PAR_VENDOR_ID);
        NSLog(@"CodecID: 0x%lx", codecID);
        if (codecID == (uint32_t)-1)
            return 1; // not ready: launchd starts us again
        if (!supported(codecID)) {
            NSLog(@"Unsupported codec, exiting.");
            return 0;
        }
        alcInit();

        checkTimer = CFRunLoopTimerCreateWithHandler(NULL, DBL_MAX, DBL_MAX, 0, 0, ^(CFRunLoopTimerRef t) { checkJack(); });
        CFRunLoopAddTimer(CFRunLoopGetMain(), checkTimer, kCFRunLoopCommonModes);

        IONotificationPortRef powerPort;
        io_object_t notifier;
        rootPort = IORegisterForSystemPower(NULL, &powerPort, powerChanged, &notifier);
        if (!rootPort) {
            NSLog(@"IORegisterForSystemPower failed");
            return 1;
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), IONotificationPortGetRunLoopSource(powerPort), kCFRunLoopCommonModes);

        static dispatch_source_t signals[3];
        const int quit[] = { SIGTERM, SIGINT, SIGHUP };
        for (int i = 0; i < 3; i++) {
            signal(quit[i], SIG_IGN);
            signals[i] = dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL, quit[i], 0, dispatch_get_main_queue());
            dispatch_source_set_event_handler(signals[i], ^{
                closeDialog();
                CFRunLoopStop(CFRunLoopGetMain());
            });
            dispatch_resume(signals[i]);
        }

        listen(kAudioObjectSystemObject, kAudioHardwarePropertyDevices, kAudioObjectPropertyScopeGlobal);
        watchDevices();
        scheduleCheck(0); // check the state at launch

        CFRunLoopRun();
        NSLog(@"Exiting.");
    }
    return 0;
}
