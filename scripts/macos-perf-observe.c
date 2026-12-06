/* WindowServer, Accessibility and process probes for the native fixtures. */
#include <ApplicationServices/ApplicationServices.h>
#include <CoreAudio/CoreAudio.h>
#include <CoreGraphics/CoreGraphics.h>
#include <inttypes.h>
#include <libproc.h>
#include <mach/mach_time.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

static int visible_popover(pid_t pid) {
    CFArrayRef windows = CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly, kCGNullWindowID);
    if (!windows) return -1;
    bool visible = false;
    for (CFIndex i = 0; i < CFArrayGetCount(windows); ++i) {
        CFDictionaryRef window = CFArrayGetValueAtIndex(windows, i);
        CFNumberRef owner = CFDictionaryGetValue(window, kCGWindowOwnerPID);
        CFDictionaryRef bounds = CFDictionaryGetValue(window, kCGWindowBounds);
        int owner_pid = 0;
        CGRect rect;
        if (owner && bounds && CFNumberGetValue(owner, kCFNumberIntType, &owner_pid) &&
            owner_pid == pid && CGRectMakeWithDictionaryRepresentation(bounds, &rect) &&
            rect.size.width >= 300 && rect.size.height >= 150) {
            visible = true;
            break;
        }
    }
    CFRelease(windows);
    return visible;
}

static int readiness(void) {
    CGDirectDisplayID display = CGMainDisplayID();
    CFDictionaryRef session = CGSessionCopyCurrentDictionary();
    bool console = session &&
        CFDictionaryGetValue(session, kCGSessionOnConsoleKey) == kCFBooleanTrue;
    if (session) CFRelease(session);
    if (!console || !CGDisplayIsActive(display) || CGDisplayIsAsleep(display)) {
        fputs("The current macOS session needs an awake, active display.\n", stderr);
        return 2;
    }
    if (!AXIsProcessTrusted()) {
        fputs("The runner lacks Accessibility access. Use an authorized GUI-session caller.\n", stderr);
        return 2;
    }
    return 0;
}

static int press_status_item(pid_t pid) {
    AXUIElementRef app = AXUIElementCreateApplication(pid);
    CFTypeRef extras = NULL, children = NULL;
    AXUIElementSetMessagingTimeout(app, 1);
    AXError error = AXUIElementCopyAttributeValue(app, kAXExtrasMenuBarAttribute, &extras);
    if (error == kAXErrorSuccess)
        error = AXUIElementCopyAttributeValue(extras, kAXChildrenAttribute, &children);
    AXUIElementRef status_item = NULL;
    CFIndex status_count = 0;
    if (error == kAXErrorSuccess) {
        for (CFIndex i = 0; i < CFArrayGetCount(children); ++i) {
            AXUIElementRef item = (AXUIElementRef)CFArrayGetValueAtIndex(children, i);
            CFTypeRef role = NULL;
            if (AXUIElementCopyAttributeValue(item, kAXRoleAttribute, &role) == kAXErrorSuccess) {
                if (CFEqual(role, kAXMenuBarItemRole)) {
                    status_item = item;
                    ++status_count;
                }
                CFRelease(role);
            }
        }
    }
    if (status_count == 1) {
        uint64_t started = clock_gettime_nsec_np(CLOCK_MONOTONIC);
        error = AXUIElementPerformAction(status_item, kAXPressAction);
        if (error == kAXErrorSuccess) printf("%" PRIu64 "\n", started);
    } else if (error == kAXErrorSuccess) {
        fprintf(stderr, "Expected one status item; found %ld\n", status_count);
        error = kAXErrorFailure;
    }
    if (children) CFRelease(children);
    if (extras) CFRelease(extras);
    CFRelease(app);
    if (error != kAXErrorSuccess) fprintf(stderr, "Status item AXPress failed (%d)\n", error);
    return error != kAXErrorSuccess;
}

static int wait_popover(pid_t pid, bool visible) {
    const uint64_t deadline = clock_gettime_nsec_np(CLOCK_MONOTONIC) + 5ULL * 1000000000;
    while (clock_gettime_nsec_np(CLOCK_MONOTONIC) < deadline) {
        int state = visible_popover(pid);
        if (state < 0) break;
        if (state == visible) {
            printf("%" PRIu64 "\n", clock_gettime_nsec_np(CLOCK_MONOTONIC));
            return 0;
        }
        usleep(4000);
    }
    fprintf(stderr, "WindowServer did not report the fixture popover %s (PID %d)\n",
            visible ? "visible" : "hidden", pid);
    return 1;
}

static OSStatus get(AudioObjectID object, AudioObjectPropertySelector key,
                    AudioObjectPropertyScope scope, void *value, UInt32 *size) {
    AudioObjectPropertyAddress addr = {key, scope, kAudioObjectPropertyElementMain};
    return AudioObjectGetPropertyData(object, &addr, 0, NULL, size, value);
}

static bool built_in_output(pid_t pid) {
    AudioObjectPropertyAddress lookup = {
        kAudioHardwarePropertyTranslatePIDToProcessObject,
        kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain
    };
    AudioObjectID process = 0;
    UInt32 size = sizeof(process);
    if (AudioObjectGetPropertyData(kAudioObjectSystemObject, &lookup, sizeof(pid),
                                     &pid, &size, &process) || !process) return false;
    UInt32 running = 0;
    size = sizeof(running);
    if (get(process, kAudioProcessPropertyIsRunningOutput, kAudioObjectPropertyScopeGlobal,
            &running, &size) || !running) return false;
    AudioObjectID devices[16];
    size = sizeof(devices);
    if (get(process, kAudioProcessPropertyDevices, kAudioObjectPropertyScopeOutput,
            devices, &size) || size != sizeof(devices[0])) return false;
    CFStringRef uid = NULL;
    size = sizeof(uid);
    if (get(devices[0], kAudioDevicePropertyDeviceUID, kAudioObjectPropertyScopeGlobal,
            &uid, &size) || !uid) return false;
    bool built_in = CFEqual(uid, CFSTR("BuiltInSpeakerDevice"));
    CFRelease(uid);
    return built_in;
}

int main(int argc, char **argv) {
    if (argc == 2 && strcmp(argv[1], "readiness") == 0) return readiness();
    if (argc != 3) return 2;
    pid_t pid = atoi(argv[2]);
    if (pid <= 0) return 2;
    if (strcmp(argv[1], "popover") == 0) {
        if (CGDisplayIsAsleep(CGMainDisplayID())) return 2;
        int state = visible_popover(pid);
        if (state < 0) return 3;
        puts(state ? "visible" : "hidden");
    } else if (strcmp(argv[1], "status-press") == 0) {
        return press_status_item(pid);
    } else if (strcmp(argv[1], "wait-visible") == 0) {
        return wait_popover(pid, true);
    } else if (strcmp(argv[1], "wait-hidden") == 0) {
        return wait_popover(pid, false);
    } else if (strcmp(argv[1], "route") == 0) {
        puts(built_in_output(pid) ? "built-in speakers" : "unverified");
    } else if (strcmp(argv[1], "memory") == 0) {
        struct rusage_info_v2 info;
        if (proc_pid_rusage(pid, RUSAGE_INFO_V2, (rusage_info_t *)&info)) return 3;
        printf("{\"rss_bytes\":%" PRIu64 ",\"physical_footprint_bytes\":%" PRIu64 "}\n",
               info.ri_resident_size, info.ri_phys_footprint);
    } else if (strcmp(argv[1], "counters") == 0) {
        struct rusage_info_v2 info;
        if (proc_pid_rusage(pid, RUSAGE_INFO_V2, (rusage_info_t *)&info)) return 3;
        mach_timebase_info_data_t timebase;
        if (mach_timebase_info(&timebase) != KERN_SUCCESS || !timebase.denom) return 4;
        uint64_t ticks = info.ri_user_time + info.ri_system_time;
        uint64_t nanoseconds = (__uint128_t)ticks * timebase.numer / timebase.denom;
        printf("{\"cpu_ticks\":%" PRIu64 ",\"cpu_ns\":%" PRIu64 ",\"intr_wakeups\":%" PRIu64
               ",\"idle_wakeups\":%" PRIu64 "}\n",
               ticks, nanoseconds, info.ri_interrupt_wkups, info.ri_pkg_idle_wkups);
    } else {
        return 2;
    }
    return 0;
}
