/* Read-only checks for the benchmark's own app and audio child. */
#include <CoreAudio/CoreAudio.h>
#include <CoreGraphics/CoreGraphics.h>
#include <inttypes.h>
#include <libproc.h>
#include <mach/mach_time.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static bool visible_popover(pid_t pid) {
    CFArrayRef windows = CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly, kCGNullWindowID);
    if (!windows) return false;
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
    if (argc != 3) return 2;
    pid_t pid = atoi(argv[2]);
    if (pid <= 0) return 2;
    if (strcmp(argv[1], "popover") == 0) {
        if (CGDisplayIsAsleep(CGMainDisplayID())) return 2;
        puts(visible_popover(pid) ? "visible" : "hidden");
    } else if (strcmp(argv[1], "route") == 0) {
        puts(built_in_output(pid) ? "built-in speakers" : "unverified");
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
