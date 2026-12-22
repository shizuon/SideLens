#include <CoreAudio/AudioServerPlugIn.h>
#include <CoreFoundation/CoreFoundation.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>

enum {
    kObjectID_Device = 3,
    kObjectID_Stream_Input = 4,
    kObjectID_Stream_Output = 7
};

static OSStatus host_properties_changed(AudioServerPlugInHostRef inHost,
                                        AudioObjectID inObjectID,
                                        UInt32 inNumberAddresses,
                                        const AudioObjectPropertyAddress *inAddresses)
{
    (void)inHost;
    (void)inObjectID;
    (void)inNumberAddresses;
    (void)inAddresses;
    return noErr;
}

static OSStatus host_copy_from_storage(AudioServerPlugInHostRef inHost,
                                       CFStringRef inKey,
                                       CFPropertyListRef *outData)
{
    (void)inHost;
    (void)inKey;
    if (outData != NULL) {
        *outData = NULL;
    }
    return noErr;
}

static OSStatus host_write_to_storage(AudioServerPlugInHostRef inHost,
                                      CFStringRef inKey,
                                      CFPropertyListRef inData)
{
    (void)inHost;
    (void)inKey;
    (void)inData;
    return noErr;
}

static OSStatus host_delete_from_storage(AudioServerPlugInHostRef inHost, CFStringRef inKey)
{
    (void)inHost;
    (void)inKey;
    return noErr;
}

static OSStatus host_request_configuration_change(AudioServerPlugInHostRef inHost,
                                                  AudioObjectID inDeviceObjectID,
                                                  UInt64 inChangeAction,
                                                  void *inChangeInfo)
{
    (void)inHost;
    (void)inDeviceObjectID;
    (void)inChangeAction;
    (void)inChangeInfo;
    return noErr;
}

static AudioServerPlugInHostInterface gHost = {
    host_properties_changed,
    host_copy_from_storage,
    host_write_to_storage,
    host_delete_from_storage,
    host_request_configuration_change
};

static void fail(const char *message)
{
    fprintf(stderr, "host_test: %s\n", message);
    exit(1);
}

static void expect_status(OSStatus status, const char *message)
{
    if (status != noErr) {
        fprintf(stderr, "host_test: %s (status %d)\n", message, (int)status);
        exit(1);
    }
}

static CFStringRef copy_cfstring_property(AudioServerPlugInDriverInterface **driver,
                                          AudioServerPlugInDriverRef driverRef,
                                          AudioObjectID objectID,
                                          AudioObjectPropertySelector selector)
{
    AudioObjectPropertyAddress address = {
        selector,
        kAudioObjectPropertyScopeGlobal,
        kAudioObjectPropertyElementMain
    };
    CFStringRef value = NULL;
    UInt32 size = 0;
    expect_status((*driver)->GetPropertyData(driverRef, objectID, 0, &address, 0, NULL,
                                             sizeof(value), &size, &value),
                  "GetPropertyData CFString failed");
    if (value == NULL) {
        fail("CFString property was NULL");
    }
    return value;
}

static int cfstring_equals(CFStringRef value, const char *expected)
{
    char buffer[256];
    if (!CFStringGetCString(value, buffer, sizeof(buffer), kCFStringEncodingUTF8)) {
        return 0;
    }
    printf("  %s\n", buffer);
    return strcmp(buffer, expected) == 0;
}

int main(int argc, char **argv)
{
    if (argc != 2) {
        fail("usage: host_test /path/to/SideLensMic.driver");
    }

    CFURLRef url = CFURLCreateFromFileSystemRepresentation(NULL,
                                                          (const UInt8 *)argv[1],
                                                          (CFIndex)strlen(argv[1]),
                                                          true);
    if (url == NULL) {
        fail("could not create bundle URL");
    }

    CFBundleRef bundle = CFBundleCreate(NULL, url);
    CFRelease(url);
    if (bundle == NULL) {
        fail("could not open driver bundle");
    }
    if (!CFBundleLoadExecutable(bundle)) {
        fail("could not load driver executable");
    }

    CFStringRef bundleID = CFBundleGetIdentifier(bundle);
    if (bundleID == NULL || !cfstring_equals(bundleID, "local.sidelens.mic")) {
        fail("bundle ID is not local.sidelens.mic");
    }

    CFDictionaryRef factories = CFBundleGetValueForInfoDictionaryKey(bundle, CFSTR("CFPlugInFactories"));
    if (factories == NULL || CFDictionaryGetCount(factories) != 1) {
        fail("expected a single CFPlugIn factory");
    }
    if (!CFDictionaryContainsKey(factories, CFSTR("E61DCE3A-B939-4D64-AFC3-7FFD266FF0B0"))) {
        fail("factory UUID mismatch");
    }
    if (CFDictionaryContainsKey(factories, CFSTR("e395c745-4eea-4d94-bb92-46224221047c"))) {
        fail("stock BlackHole factory UUID is still present");
    }

    void *(*factory)(CFAllocatorRef, CFUUIDRef) =
        (void *(*)(CFAllocatorRef, CFUUIDRef))CFBundleGetFunctionPointerForName(bundle, CFSTR("BlackHole_Create"));
    if (factory == NULL) {
        fail("BlackHole_Create was not found");
    }

    AudioServerPlugInDriverRef driverRef = (AudioServerPlugInDriverRef)factory(NULL, kAudioServerPlugInTypeUUID);
    if (driverRef == NULL) {
        fail("factory did not return a driver");
    }

    AudioServerPlugInDriverInterface **driver = (AudioServerPlugInDriverInterface **)driverRef;
    expect_status((*driver)->Initialize(driverRef, &gHost), "Initialize failed");

    printf("device name:\n");
    CFStringRef name = copy_cfstring_property(driver, driverRef, kObjectID_Device, kAudioObjectPropertyName);
    if (!cfstring_equals(name, "SideLens Mic 2ch")) {
        fail("device name mismatch");
    }
    CFRelease(name);

    printf("device UID:\n");
    CFStringRef uid = copy_cfstring_property(driver, driverRef, kObjectID_Device, kAudioDevicePropertyDeviceUID);
    if (!cfstring_equals(uid, "SideLensMic2ch_UID")) {
        fail("device UID mismatch");
    }
    CFRelease(uid);

    printf("manufacturer:\n");
    CFStringRef manufacturer = copy_cfstring_property(driver, driverRef, kObjectID_Device, kAudioObjectPropertyManufacturer);
    if (!cfstring_equals(manufacturer, "SideLens")) {
        fail("manufacturer mismatch");
    }
    CFRelease(manufacturer);

    AudioObjectPropertyAddress rateAddress = {
        kAudioDevicePropertyNominalSampleRate,
        kAudioObjectPropertyScopeGlobal,
        kAudioObjectPropertyElementMain
    };
    Float64 sampleRate = 0;
    UInt32 size = 0;
    expect_status((*driver)->GetPropertyData(driverRef, kObjectID_Device, 0, &rateAddress, 0, NULL,
                                             sizeof(sampleRate), &size, &sampleRate),
                  "could not read sample rate");
    printf("nominal sample rate: %.0f\n", sampleRate);
    if (sampleRate != 48000.0) {
        fail("nominal sample rate is not 48000");
    }

    AudioObjectPropertyAddress availableAddress = {
        kAudioDevicePropertyAvailableNominalSampleRates,
        kAudioObjectPropertyScopeGlobal,
        kAudioObjectPropertyElementMain
    };
    expect_status((*driver)->GetPropertyDataSize(driverRef, kObjectID_Device, 0, &availableAddress, 0, NULL, &size),
                  "could not size available sample rates");
    UInt32 rateCount = size / sizeof(AudioValueRange);
    AudioValueRange *ranges = calloc(rateCount, sizeof(AudioValueRange));
    if (ranges == NULL) {
        fail("out of memory");
    }
    expect_status((*driver)->GetPropertyData(driverRef, kObjectID_Device, 0, &availableAddress, 0, NULL,
                                             size, &size, ranges),
                  "could not read available sample rates");
    int has48k = 0;
    for (UInt32 i = 0; i < rateCount; i++) {
        if (ranges[i].mMinimum == 48000.0 && ranges[i].mMaximum == 48000.0) {
            has48k = 1;
        }
    }
    free(ranges);
    if (!has48k) {
        fail("48 kHz is not in the available sample rates");
    }
    printf("48 kHz supported: yes\n");

    AudioObjectPropertyAddress formatAddress = {
        kAudioStreamPropertyVirtualFormat,
        kAudioObjectPropertyScopeGlobal,
        kAudioObjectPropertyElementMain
    };
    AudioStreamBasicDescription format;
    memset(&format, 0, sizeof(format));
    expect_status((*driver)->GetPropertyData(driverRef, kObjectID_Stream_Output, 0, &formatAddress, 0, NULL,
                                             sizeof(format), &size, &format),
                  "could not read output stream format");
    printf("channels: %u\n", (unsigned)format.mChannelsPerFrame);
    if (format.mChannelsPerFrame != 2) {
        fail("channel count is not 2");
    }

    expect_status((*driver)->StartIO(driverRef, kObjectID_Device, 1), "StartIO failed");

    const UInt32 frames = 64;
    Float32 output[64 * 2];
    Float32 input[64 * 2];
    for (UInt32 i = 0; i < frames * 2; i++) {
        output[i] = (Float32)(i + 1) / 256.0f;
        input[i] = 0;
    }

    AudioServerPlugInIOCycleInfo cycle;
    memset(&cycle, 0, sizeof(cycle));
    cycle.mIOCycleCounter = 1;
    cycle.mOutputTime.mSampleTime = 0;
    cycle.mInputTime.mSampleTime = 0;
    cycle.mCurrentTime.mSampleTime = 0;

    expect_status((*driver)->DoIOOperation(driverRef, kObjectID_Device, kObjectID_Stream_Output, 1,
                                           kAudioServerPlugInIOOperationWriteMix, frames, &cycle, output, NULL),
                  "WriteMix failed");
    expect_status((*driver)->DoIOOperation(driverRef, kObjectID_Device, kObjectID_Stream_Input, 1,
                                           kAudioServerPlugInIOOperationReadInput, frames, &cycle, input, NULL),
                  "ReadInput failed");

    for (UInt32 i = 0; i < frames * 2; i++) {
        if (fabsf(input[i] - output[i]) > 1.0e-6f) {
            fail("loopback samples did not match");
        }
    }
    printf("pass-thru: output samples matched input\n");

    expect_status((*driver)->StopIO(driverRef, kObjectID_Device, 1), "StopIO failed");
    CFBundleUnloadExecutable(bundle);
    CFRelease(bundle);
    printf("host_test: ok\n");
    return 0;
}
