#import "CHeliosBridge.h"
#import <IOKit/pwr_mgt/IOPMLib.h>
#import <dlfcn.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <stdatomic.h>
#import <math.h>

// ============================================================================
// Dynamic Framework Loader Helpers
// ============================================================================

static void *ODGetSkyLightHandle(void) {
    static void *handle = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        handle = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY | RTLD_GLOBAL);
    });
    return handle;
}

static void *ODGetCoreDisplayHandle(void) {
    static void *handle = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        handle = dlopen("/System/Library/Frameworks/CoreDisplay.framework/CoreDisplay", RTLD_LAZY | RTLD_GLOBAL);
    });
    return handle;
}

static void *ODGetDisplayServicesHandle(void) {
    static void *handle = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        handle = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY | RTLD_GLOBAL);
    });
    return handle;
}

static void *ODGetCoreBrightnessHandle(void) {
    static void *handle = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        handle = dlopen("/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness", RTLD_LAZY | RTLD_GLOBAL);
    });
    return handle;
}

static void *ODGetIOMFBHandle(void) {
    static void *handle = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        handle = dlopen("/System/Library/PrivateFrameworks/IOMobileFramebuffer.framework/IOMobileFramebuffer", RTLD_LAZY | RTLD_GLOBAL);
    });
    return handle;
}

static void *ODGetOSDHandle(void) {
    static void *handle = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        handle = dlopen("/System/Library/PrivateFrameworks/OSD.framework/OSD", RTLD_LAZY | RTLD_GLOBAL);
    });
    return handle;
}

static void *ODGetSidecarHandle(void) {
    static void *handle = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        handle = dlopen("/System/Library/PrivateFrameworks/SidecarCore.framework/SidecarCore", RTLD_LAZY | RTLD_GLOBAL);
    });
    return handle;
}

static void *ODGetIOKitHandle(void) {
    static void *handle = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        handle = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY | RTLD_GLOBAL);
    });
    return handle;
}

static void *ODGetCoreAudioHandle(void) {
    static void *handle = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        handle = dlopen("/System/Library/Frameworks/CoreAudio.framework/CoreAudio", RTLD_LAZY | RTLD_GLOBAL);
    });
    return handle;
}

// ============================================================================
// 1. SkyLight / CoreGraphics / CoreDisplay Implementations
// ============================================================================

CGError ODConfigureDisplayEnabled(CGDisplayConfigRef config, CGDirectDisplayID displayID, BOOL enabled) {
    typedef CGError (*FnType)(CGDisplayConfigRef, CGDirectDisplayID, bool);
    static FnType fn = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        fn = (FnType)dlsym(ODGetSkyLightHandle(), "CGSConfigureDisplayEnabled");
        if (!fn) fn = (FnType)dlsym(RTLD_DEFAULT, "CGSConfigureDisplayEnabled");
    });
    if (!fn) return kCGErrorNotImplemented;
    return fn(config, displayID, enabled ? true : false);
}

CGError ODGetAllWindowServerDisplays(CGDirectDisplayID *outDisplays, uint32_t maxDisplays, uint32_t *outCount) {
    typedef CGError (*FnType)(uint32_t, CGDirectDisplayID *, uint32_t *);
    static FnType fn = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        fn = (FnType)dlsym(ODGetSkyLightHandle(), "CGSGetDisplayList");
        if (!fn) fn = (FnType)dlsym(RTLD_DEFAULT, "CGSGetDisplayList");
    });
    if (fn) {
        return fn(maxDisplays, outDisplays, outCount);
    }
    return CGGetOnlineDisplayList(maxDisplays, outDisplays, outCount);
}

CGError ODConfigureDisplayModeNumber(CGDisplayConfigRef config, CGDirectDisplayID displayID, int32_t modeNumber) {
    typedef CGError (*FnType)(CGDisplayConfigRef, CGDirectDisplayID, int32_t);
    static FnType fn = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        fn = (FnType)dlsym(ODGetSkyLightHandle(), "CGSConfigureDisplayMode");
        if (!fn) fn = (FnType)dlsym(RTLD_DEFAULT, "CGSConfigureDisplayMode");
    });
    if (!fn) return kCGErrorNotImplemented;
    return fn(config, displayID, modeNumber);
}

CGError ODSetDisplayRotation(CGDirectDisplayID displayID, int32_t angleDegrees) {
    typedef CGError (*FnType)(CGDirectDisplayID, int32_t);
    static FnType fn = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        fn = (FnType)dlsym(ODGetSkyLightHandle(), "SLSSetDisplayRotation");
    });
    if (!fn) return kCGErrorNotImplemented;
    return fn(displayID, angleDegrees);
}

BOOL ODDisplaySupportsHDR(CGDirectDisplayID displayID) {
    typedef bool (*FnType)(CGDirectDisplayID);
    static FnType fn = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        fn = (FnType)dlsym(ODGetSkyLightHandle(), "SLSDisplaySupportsHDRMode");
    });
    return fn ? (BOOL)fn(displayID) : NO;
}

BOOL ODDisplayIsHDREnabled(CGDirectDisplayID displayID) {
    typedef bool (*FnType)(CGDirectDisplayID);
    static FnType fn = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        fn = (FnType)dlsym(ODGetSkyLightHandle(), "SLSDisplayIsHDRModeEnabled");
    });
    return fn ? (BOOL)fn(displayID) : NO;
}

CGError ODDisplaySetHDREnabled(CGDirectDisplayID displayID, BOOL enabled) {
    typedef CGError (*FnType)(CGDirectDisplayID, bool);
    static FnType fn = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        fn = (FnType)dlsym(ODGetSkyLightHandle(), "SLSDisplaySetHDRModeEnabled");
    });
    if (!fn) return kCGErrorNotImplemented;
    return fn(displayID, enabled ? true : false);
}

CGError ODDisplaySetUnderscan(CGDirectDisplayID displayID, float underscan) {
    typedef CGError (*FnType)(CGDirectDisplayID, float);
    static FnType fn = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        fn = (FnType)dlsym(ODGetSkyLightHandle(), "SLSDisplaySetUnderscan");
    });
    if (!fn) return kCGErrorNotImplemented;
    return fn(displayID, underscan);
}

BOOL ODIsDisplayModeProMotion(CGDirectDisplayID displayID, int32_t modeNumber) {
    typedef CGError (*FnType)(CGDirectDisplayID, int32_t, bool *);
    static FnType fn = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        fn = (FnType)dlsym(ODGetSkyLightHandle(), "SLSIsDisplayModeProMotion");
    });
    if (!fn) return NO;
    bool outVal = false;
    return (fn(displayID, modeNumber, &outVal) == kCGErrorSuccess) ? (BOOL)outVal : NO;
}

BOOL ODIsDisplayModeVRR(CGDirectDisplayID displayID, int32_t modeNumber) {
    typedef CGError (*FnType)(CGDirectDisplayID, int32_t, bool *);
    static FnType fn = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        fn = (FnType)dlsym(ODGetSkyLightHandle(), "SLSIsDisplayModeVRR");
    });
    if (!fn) return NO;
    bool outVal = false;
    return (fn(displayID, modeNumber, &outVal) == kCGErrorSuccess) ? (BOOL)outVal : NO;
}

double ODGetDisplayModeMinRefreshRate(CGDirectDisplayID displayID, int32_t modeNumber) {
    typedef CGError (*FnType)(CGDirectDisplayID, int32_t, float *);
    static FnType fn = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        fn = (FnType)dlsym(ODGetSkyLightHandle(), "SLSGetDisplayModeMinRefreshRate");
    });
    if (!fn) return 0.0;
    float outRate = 0.0f;
    return (fn(displayID, modeNumber, &outRate) == kCGErrorSuccess) ? (double)outRate : 0.0;
}

int32_t ODDisplayGetPresetCount(CGDirectDisplayID displayID) {
    typedef int32_t (*FnType)(CGDirectDisplayID);
    static FnType fn = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        fn = (FnType)dlsym(ODGetSkyLightHandle(), "SLSDisplayGetPresetCount");
    });
    return fn ? fn(displayID) : 0;
}

int32_t ODDisplayGetActivePresetIndex(CGDirectDisplayID displayID) {
    typedef int32_t (*FnType)(CGDirectDisplayID);
    static FnType fn = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        fn = (FnType)dlsym(ODGetSkyLightHandle(), "SLSDisplayGetActivePresetIndex");
    });
    return fn ? fn(displayID) : -1;
}

BOOL ODDisplaySetActivePresetIndex(CGDirectDisplayID displayID, int32_t index) {
    typedef CGError (*FnType)(CGDirectDisplayID, int32_t);
    static FnType fn = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        fn = (FnType)dlsym(ODGetSkyLightHandle(), "SLSDisplaySetActivePresetIndex");
    });
    if (!fn) return NO;
    return fn(displayID, index) == kCGErrorSuccess;
}

NSDictionary * _Nullable ODDisplayCopyPresetInfo(CGDirectDisplayID displayID, int32_t index) {
    typedef CFDictionaryRef (*FnType)(CGDirectDisplayID, int32_t);
    static FnType fn = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        fn = (FnType)dlsym(ODGetSkyLightHandle(), "SLSDisplayCopyPreset");
    });
    if (!fn) return nil;
    CFDictionaryRef dict = fn(displayID, index);
    return dict ? CFBridgingRelease(dict) : nil;
}

NSDictionary * _Nullable ODCopyCoreDisplayInfoDictionary(CGDirectDisplayID displayID) {
    typedef CFDictionaryRef (*FnType)(CGDirectDisplayID);
    static FnType fn = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        fn = (FnType)dlsym(ODGetCoreDisplayHandle(), "CoreDisplay_DisplayCreateInfoDictionary");
    });
    if (!fn) return nil;
    CFDictionaryRef dict = fn(displayID);
    return dict ? CFBridgingRelease(dict) : nil;
}

BOOL ODGetSystemDarkMode(void) {
    typedef bool (*FnType)(void);
    static FnType fn = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        fn = (FnType)dlsym(ODGetSkyLightHandle(), "SLSGetAppearanceThemeLegacy");
    });
    if (fn) return (BOOL)fn();
    NSString *style = [[NSUserDefaults standardUserDefaults] stringForKey:@"AppleInterfaceStyle"];
    return [style isEqualToString:@"Dark"];
}

void ODSetSystemDarkMode(BOOL dark) {
    typedef void (*FnType)(bool);
    static FnType fn = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        fn = (FnType)dlsym(ODGetSkyLightHandle(), "SLSSetAppearanceThemeLegacy");
    });
    if (fn) {
        fn(dark ? true : false);
    }
}

CGImageRef _Nullable ODCaptureWindowRetinaImage(uint32_t windowNumber) {
    // CGWindowListCreateImage(CGRectNull, kCGWindowListOptionIncludingWindow, windowID, kCGWindowImageBestResolution | kCGWindowImageBoundsIgnoreFraming)
    typedef CGImageRef _Nullable (*CaptureFn)(CGRect, uint32_t, uint32_t, uint32_t);
    static CaptureFn fn = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        fn = (CaptureFn)dlsym(RTLD_DEFAULT, "CGWindowListCreateImage");
    });
    if (!fn || windowNumber == 0) return NULL;
    // 0x08 = kCGWindowListOptionIncludingWindow; 0x01 = kCGWindowImageBoundsIgnoreFraming, 0x08 = kCGWindowImageBestResolution -> 0x09
    return fn(CGRectNull, 0x08, windowNumber, 0x09);
}

BOOL ODWakeLocalDisplayActivity(void) {
    IOPMAssertionID assertionID = kIOPMNullAssertionID;
    IOReturn ret = IOPMAssertionDeclareUserActivity(
        CFSTR("Helios Built-in Display Auto-Recovery"),
        kIOPMUserActiveLocal,
        &assertionID
    );
    return ret == kIOReturnSuccess;
}

// ============================================================================
// 2. Virtual Display Wrapper (CGVirtualDisplay*)
// ============================================================================

@protocol ODCGVirtualDisplayModeProto <NSObject>
- (instancetype)initWithWidth:(uint32_t)width height:(uint32_t)height refreshRate:(double)refreshRate;
@end

@protocol ODCGVirtualDisplaySettingsProto <NSObject>
- (void)setHiDPI:(uint32_t)hiDPI;
- (void)setRotation:(uint32_t)rotation;
- (void)setModes:(NSArray *)modes;
@end

@protocol ODCGVirtualDisplayDescriptorProto <NSObject>
- (void)setName:(NSString *)name;
- (void)setVendorID:(uint32_t)vendorID;
- (void)setProductID:(uint32_t)productID;
- (void)setSerialNum:(uint32_t)serialNum;
- (void)setSizeInMillimeters:(CGSize)size;
- (void)setMaxPixelsWide:(uint32_t)maxW;
- (void)setMaxPixelsHigh:(uint32_t)maxH;
- (void)setDispatchQueue:(dispatch_queue_t)queue;
- (void)setRedPrimary:(CGPoint)pt;
- (void)setGreenPrimary:(CGPoint)pt;
- (void)setBluePrimary:(CGPoint)pt;
- (void)setWhitePoint:(CGPoint)pt;
@end

@protocol ODCGVirtualDisplayProto <NSObject>
- (instancetype)initWithDescriptor:(id)descriptor;
- (BOOL)applySettings:(id)settings;
- (uint32_t)displayID;
@end

@implementation ODVirtualModeSpec
- (instancetype)initWithWidth:(uint32_t)width height:(uint32_t)height refreshRate:(double)refreshRate {
    if ((self = [super init])) {
        _width = width;
        _height = height;
        _refreshRate = refreshRate;
    }
    return self;
}
@end

@implementation ODVirtualDisplayInstance {
    id _backingVirtualDisplay;
    dispatch_queue_t _queue;
}

+ (BOOL)isSupported {
    return NSClassFromString(@"CGVirtualDisplay") != nil &&
           NSClassFromString(@"CGVirtualDisplayDescriptor") != nil &&
           NSClassFromString(@"CGVirtualDisplayMode") != nil &&
           NSClassFromString(@"CGVirtualDisplaySettings") != nil;
}

- (nullable instancetype)initWithName:(NSString *)name
                             vendorID:(uint32_t)vendorID
                            productID:(uint32_t)productID
                            serialNum:(uint32_t)serialNum
                    sizeInMillimeters:(CGSize)sizeMM
                        maxPixelsWide:(uint32_t)maxWide
                        maxPixelsHigh:(uint32_t)maxHigh
                                hiDPI:(BOOL)hiDPI
                             rotation:(uint32_t)rotation
                                modes:(NSArray<ODVirtualModeSpec *> *)modes {
    if (![ODVirtualDisplayInstance isSupported]) return nil;
    if ((self = [super init])) {
        _name = [name copy];
        _vendorID = vendorID;
        _productID = productID;
        _serialNum = serialNum;
        _queue = dispatch_queue_create("com.helios.virtualdisplay", DISPATCH_QUEUE_SERIAL);

        Class descCls = NSClassFromString(@"CGVirtualDisplayDescriptor");
        id<ODCGVirtualDisplayDescriptorProto> desc = [[descCls alloc] init];
        [desc setName:name];
        [desc setVendorID:vendorID];
        [desc setProductID:productID];
        [desc setSerialNum:serialNum];
        [desc setSizeInMillimeters:sizeMM];
        [desc setMaxPixelsWide:maxWide];
        [desc setMaxPixelsHigh:maxHigh];
        [desc setDispatchQueue:_queue];
        // Display P3 primaries
        [desc setRedPrimary:CGPointMake(0.680, 0.320)];
        [desc setGreenPrimary:CGPointMake(0.265, 0.690)];
        [desc setBluePrimary:CGPointMake(0.150, 0.060)];
        [desc setWhitePoint:CGPointMake(0.3127, 0.3290)];

        Class vdCls = NSClassFromString(@"CGVirtualDisplay");
        id<ODCGVirtualDisplayProto> vd = [(id<ODCGVirtualDisplayProto>)[vdCls alloc] initWithDescriptor:desc];
        if (!vd) return nil;
        _backingVirtualDisplay = vd;

        if (![self updateModes:modes hiDPI:hiDPI rotation:rotation]) {
            return nil;
        }
    }
    return self;
}

- (CGDirectDisplayID)displayID {
    if (!_backingVirtualDisplay) return kCGNullDirectDisplay;
    return [(id<ODCGVirtualDisplayProto>)_backingVirtualDisplay displayID];
}

- (BOOL)updateModes:(NSArray<ODVirtualModeSpec *> *)modes
              hiDPI:(BOOL)hiDPI
           rotation:(uint32_t)rotation {
    if (!_backingVirtualDisplay) return NO;
    Class modeCls = NSClassFromString(@"CGVirtualDisplayMode");
    Class settingsCls = NSClassFromString(@"CGVirtualDisplaySettings");
    NSMutableArray *cgModes = [NSMutableArray arrayWithCapacity:modes.count];
    for (ODVirtualModeSpec *spec in modes) {
        id<ODCGVirtualDisplayModeProto> m = [(id<ODCGVirtualDisplayModeProto>)[modeCls alloc]
                                             initWithWidth:spec.width
                                                    height:spec.height
                                               refreshRate:spec.refreshRate];
        if (m) [cgModes addObject:m];
    }
    id<ODCGVirtualDisplaySettingsProto> settings = [[settingsCls alloc] init];
    [settings setHiDPI:hiDPI ? 1 : 0];
    [settings setRotation:rotation];
    [settings setModes:cgModes];
    return [(id<ODCGVirtualDisplayProto>)_backingVirtualDisplay applySettings:settings];
}

- (void)dealloc {
    _backingVirtualDisplay = nil;
}

@end

// ============================================================================
// 3. Apple Silicon Hardware I2C / DDC / DPCD / IOMobileFramebuffer Matching
// ============================================================================

typedef CFTypeRef ODIOAVServiceRef;
typedef CFTypeRef ODIODPDeviceRef;
typedef CFTypeRef ODIOAVVideoInterfaceRef;
typedef mach_port_t ODIOMobileFramebufferRef;

static uint16_t ODReadBE16(const uint8_t *p) { return (uint16_t)((p[0] << 8) | p[1]); }
static uint16_t ODReadLE16(const uint8_t *p) { return (uint16_t)(p[0] | (p[1] << 8)); }
static uint32_t ODReadLE32(const uint8_t *p) { return (uint32_t)(p[0] | (p[1] << 8) | (p[2] << 16) | (p[3] << 24)); }

static void ODExtractEDIDIdentity(NSData *edid, uint32_t *outVendor, uint32_t *outProduct, uint32_t *outSerial) {
    if (!edid || edid.length < 16) return;
    const uint8_t *b = (const uint8_t *)edid.bytes;
    if (outVendor) *outVendor = ODReadBE16(b + 8);
    if (outProduct) *outProduct = ODReadLE16(b + 10);
    if (outSerial) *outSerial = ODReadLE32(b + 12);
}

/// Find matching DCPAVServiceProxy io_service_t for a CGDirectDisplayID on Apple Silicon.
static io_service_t ODFindMatchingAVServiceProxy(CGDirectDisplayID displayID) {
    if (CGDisplayIsBuiltin(displayID)) return IO_OBJECT_NULL;

    typedef ODIOAVServiceRef (*CreateAVFn)(CFAllocatorRef, io_service_t);
    typedef IOReturn (*CopyEDIDFn)(ODIOAVServiceRef, CFDataRef *);
    static CreateAVFn createAV = NULL;
    static CopyEDIDFn copyEDID = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        createAV = (CreateAVFn)dlsym(ODGetIOKitHandle(), "IOAVServiceCreateWithService");
        copyEDID = (CopyEDIDFn)dlsym(ODGetIOKitHandle(), "IOAVServiceCopyEDID");
    });

    uint32_t targetVendor = CGDisplayVendorNumber(displayID);
    uint32_t targetModel = CGDisplayModelNumber(displayID);
    uint32_t targetSerial = CGDisplaySerialNumber(displayID);

    io_iterator_t iter = IO_OBJECT_NULL;
    if (IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("DCPAVServiceProxy"), &iter) != KERN_SUCCESS) {
        return IO_OBJECT_NULL;
    }

    io_service_t fallbackExternal = IO_OBJECT_NULL;
    io_service_t exactMatch = IO_OBJECT_NULL;
    io_service_t service = IO_OBJECT_NULL;

    while ((service = IOIteratorNext(iter)) != IO_OBJECT_NULL) {
        CFTypeRef locRef = IORegistryEntryCreateCFProperty(service, CFSTR("Location"), kCFAllocatorDefault, 0);
        BOOL isExternal = NO;
        if (locRef && CFGetTypeID(locRef) == CFStringGetTypeID()) {
            isExternal = CFEqual(locRef, CFSTR("External"));
        }
        if (locRef) CFRelease(locRef);

        if (!isExternal) {
            IOObjectRelease(service);
            continue;
        }

        if (createAV && copyEDID) {
            ODIOAVServiceRef av = createAV(kCFAllocatorDefault, service);
            if (av) {
                CFDataRef edidRef = NULL;
                if (copyEDID(av, &edidRef) == KERN_SUCCESS && edidRef) {
                    NSData *edid = (__bridge_transfer NSData *)edidRef;
                    uint32_t v = 0, p = 0, s = 0;
                    ODExtractEDIDIdentity(edid, &v, &p, &s);
                    if (v == targetVendor && p == targetModel && (targetSerial == 0 || s == 0 || s == targetSerial)) {
                        exactMatch = service;
                        CFRelease(av);
                        break;
                    }
                }
                CFRelease(av);
            }
        }

        if (fallbackExternal == IO_OBJECT_NULL) {
            IOObjectRetain(service);
            fallbackExternal = service;
        }
        IOObjectRelease(service);
    }
    IOObjectRelease(iter);

    if (exactMatch != IO_OBJECT_NULL) {
        if (fallbackExternal != IO_OBJECT_NULL) IOObjectRelease(fallbackExternal);
        return exactMatch;
    }
    return fallbackExternal;
}

static ODIOAVServiceRef ODCreateAVServiceForDisplay(CGDirectDisplayID displayID) {
    typedef ODIOAVServiceRef (*CreateAVFn)(CFAllocatorRef, io_service_t);
    static CreateAVFn createAV = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        createAV = (CreateAVFn)dlsym(ODGetIOKitHandle(), "IOAVServiceCreateWithService");
    });
    if (!createAV) return NULL;
    io_service_t proxy = ODFindMatchingAVServiceProxy(displayID);
    if (proxy == IO_OBJECT_NULL) return NULL;
    ODIOAVServiceRef av = createAV(kCFAllocatorDefault, proxy);
    IOObjectRelease(proxy);
    return av;
}

/// Find matching IODPDevice io_service_t for DPCD AUX operations.
static ODIODPDeviceRef ODCreateDPDeviceForDisplay(CGDirectDisplayID displayID) {
    if (CGDisplayIsBuiltin(displayID)) return NULL;
    typedef ODIODPDeviceRef (*CreateDPFn)(CFAllocatorRef, io_service_t);
    static CreateDPFn createDP = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        createDP = (CreateDPFn)dlsym(ODGetIOKitHandle(), "IODPDeviceCreateWithService");
    });
    if (!createDP) return NULL;

    io_iterator_t iter = IO_OBJECT_NULL;
    if (IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("DCPDPDeviceProxy"), &iter) != KERN_SUCCESS) {
        if (IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("AppleDCDPDevice"), &iter) != KERN_SUCCESS) {
            return NULL;
        }
    }
    io_service_t service = IO_OBJECT_NULL;
    ODIODPDeviceRef result = NULL;
    while ((service = IOIteratorNext(iter)) != IO_OBJECT_NULL) {
        ODIODPDeviceRef dp = createDP(kCFAllocatorDefault, service);
        IOObjectRelease(service);
        if (dp) {
            result = dp;
            break;
        }
    }
    IOObjectRelease(iter);
    return result;
}

/// Find matching IOMobileFramebufferShim io_service_t for a CGDirectDisplayID.
static io_service_t ODFindFramebufferService(CGDirectDisplayID displayID) {
    BOOL wantBuiltin = CGDisplayIsBuiltin(displayID) != 0;
    uint32_t targetVendor = CGDisplayVendorNumber(displayID);
    uint32_t targetProduct = CGDisplayModelNumber(displayID);

    io_iterator_t iter = IO_OBJECT_NULL;
    if (IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOMobileFramebufferShim"), &iter) != KERN_SUCCESS &&
        IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("AppleCLCD2"), &iter) != KERN_SUCCESS) {
        return IO_OBJECT_NULL;
    }

    io_service_t service = IO_OBJECT_NULL;
    io_service_t fallback = IO_OBJECT_NULL;
    while ((service = IOIteratorNext(iter)) != IO_OBJECT_NULL) {
        io_string_t pathBuf = {0};
        IORegistryEntryGetPath(service, kIOServicePlane, pathBuf);
        NSString *pathStr = [NSString stringWithUTF8String:pathBuf];
        BOOL isInternalEntry = [pathStr containsString:@"disp0"];

        if (wantBuiltin && isInternalEntry) {
            if (fallback != IO_OBJECT_NULL) IOObjectRelease(fallback);
            IOObjectRelease(iter);
            return service;
        }
        if (!wantBuiltin && !isInternalEntry) {
            CFTypeRef attrs = IORegistryEntryCreateCFProperty(service, CFSTR("DisplayAttributes"), kCFAllocatorDefault, 0);
            if (attrs && CFGetTypeID(attrs) == CFDictionaryGetTypeID()) {
                NSDictionary *dict = (__bridge NSDictionary *)attrs;
                NSDictionary *prodAttrs = dict[@"ProductAttributes"];
                uint32_t mfg = [prodAttrs[@"ManufacturerID"] unsignedIntValue];
                uint32_t pid = [prodAttrs[@"ProductID"] unsignedIntValue];
                if (mfg == targetVendor || pid == targetProduct) {
                    CFRelease(attrs);
                    if (fallback != IO_OBJECT_NULL) IOObjectRelease(fallback);
                    IOObjectRelease(iter);
                    return service;
                }
            }
            if (attrs) CFRelease(attrs);
            if (fallback == IO_OBJECT_NULL) {
                IOObjectRetain(service);
                fallback = service;
            }
        }
        IOObjectRelease(service);
    }
    IOObjectRelease(iter);
    return fallback;
}

NSData * _Nullable ODHardwareReadI2CEDID(CGDirectDisplayID displayID) {
    ODIOAVServiceRef av = ODCreateAVServiceForDisplay(displayID);
    if (!av) return nil;
    typedef IOReturn (*CopyEDIDFn)(ODIOAVServiceRef, CFDataRef *);
    static CopyEDIDFn copyEDID = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        copyEDID = (CopyEDIDFn)dlsym(ODGetIOKitHandle(), "IOAVServiceCopyEDID");
    });
    NSData *result = nil;
    if (copyEDID) {
        CFDataRef dataRef = NULL;
        if (copyEDID(av, &dataRef) == KERN_SUCCESS && dataRef) {
            result = (__bridge_transfer NSData *)dataRef;
        }
    }
    CFRelease(av);
    return result;
}

BOOL ODHardwareSetVolatileEDID(CGDirectDisplayID displayID, NSData * _Nullable edidData) {
    ODIOAVServiceRef av = ODCreateAVServiceForDisplay(displayID);
    if (!av) return NO;
    typedef IOReturn (*SetVirtualEDIDFn)(ODIOAVServiceRef, uint32_t, CFDataRef _Nullable);
    static SetVirtualEDIDFn fn = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        fn = (SetVirtualEDIDFn)dlsym(ODGetIOKitHandle(), "IOAVServiceSetVirtualEDIDMode");
    });
    BOOL ok = NO;
    if (fn) {
        uint32_t mode = (edidData != nil && edidData.length >= 128) ? 1 : 0;
        ok = (fn(av, mode, (__bridge CFDataRef)edidData) == KERN_SUCCESS);
    }
    CFRelease(av);
    return ok;
}

BOOL ODHardwareDDCWrite(CGDirectDisplayID displayID,
                        const uint8_t *payload,
                        uint32_t length,
                        BOOL useAlternateAddress) {
    if (!payload || length == 0) return NO;
    ODIOAVServiceRef av = ODCreateAVServiceForDisplay(displayID);
    if (!av) return NO;

    typedef IOReturn (*WriteI2CFn)(ODIOAVServiceRef, uint32_t, uint32_t, void *, uint32_t);
    static WriteI2CFn writeFn = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        writeFn = (WriteI2CFn)dlsym(ODGetIOKitHandle(), "IOAVServiceWriteI2C");
    });

    BOOL ok = NO;
    if (writeFn) {
        uint32_t chipAddr = 0x37;
        uint32_t dataAddr = useAlternateAddress ? 0x50 : 0x51;
        NSMutableData *buf = [NSMutableData dataWithBytes:payload length:length];
        for (int attempt = 0; attempt < 2; attempt++) {
            if (writeFn(av, chipAddr, dataAddr, buf.mutableBytes, length) == KERN_SUCCESS) {
                ok = YES;
                break;
            }
            usleep(20000);
        }
    }
    CFRelease(av);
    return ok;
}

BOOL ODHardwareDDCRead(CGDirectDisplayID displayID,
                       uint8_t subAddress,
                       uint8_t *outBuffer,
                       uint32_t length) {
    if (!outBuffer || length == 0) return NO;
    ODIOAVServiceRef av = ODCreateAVServiceForDisplay(displayID);
    if (!av) return NO;

    typedef IOReturn (*ReadI2CFn)(ODIOAVServiceRef, uint32_t, uint32_t, void *, uint32_t);
    static ReadI2CFn readFn = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        readFn = (ReadI2CFn)dlsym(ODGetIOKitHandle(), "IOAVServiceReadI2C");
    });

    BOOL ok = NO;
    if (readFn) {
        usleep(40000);
        ok = (readFn(av, 0x37, subAddress, outBuffer, length) == KERN_SUCCESS);
    }
    CFRelease(av);
    return ok;
}

BOOL ODHardwareReadDPCD(CGDirectDisplayID displayID,
                        uint32_t startAddress,
                        uint8_t *outBuffer,
                        uint32_t length) {
    if (!outBuffer || length == 0) return NO;
    ODIODPDeviceRef dp = ODCreateDPDeviceForDisplay(displayID);
    if (!dp) return NO;

    typedef IOReturn (*ReadDPCDFn)(ODIODPDeviceRef, uint32_t, void *, uint32_t);
    static ReadDPCDFn fn = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        fn = (ReadDPCDFn)dlsym(ODGetIOKitHandle(), "IODPDeviceReadDPCD");
    });

    BOOL ok = NO;
    if (fn) {
        ok = (fn(dp, startAddress, outBuffer, length) == KERN_SUCCESS);
    }
    CFRelease(dp);
    return ok;
}

BOOL ODHardwareWriteDPCD(CGDirectDisplayID displayID,
                         uint32_t startAddress,
                         const uint8_t *buffer,
                         uint32_t length) {
    if (!buffer || length == 0) return NO;
    ODIODPDeviceRef dp = ODCreateDPDeviceForDisplay(displayID);
    if (!dp) return NO;

    typedef IOReturn (*WriteDPCDFn)(ODIODPDeviceRef, uint32_t, const void *, uint32_t);
    static WriteDPCDFn fn = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        fn = (WriteDPCDFn)dlsym(ODGetIOKitHandle(), "IODPDeviceWriteDPCD");
    });

    BOOL ok = NO;
    if (fn) {
        ok = (fn(dp, startAddress, buffer, length) == KERN_SUCCESS);
    }
    CFRelease(dp);
    return ok;
}

ODHardwareLinkInfo ODHardwareGetLinkInfo(CGDirectDisplayID displayID) {
    ODHardwareLinkInfo info;
    memset(&info, 0, sizeof(info));
    info.vendorID = CGDisplayVendorNumber(displayID);
    info.productID = CGDisplayModelNumber(displayID);
    info.serialNumber = CGDisplaySerialNumber(displayID);

    io_service_t fb = ODFindFramebufferService(displayID);
    if (fb == IO_OBJECT_NULL) return info;

    info.available = YES;
    io_string_t pathBuf = {0};
    if (IORegistryEntryGetPath(fb, kIOServicePlane, pathBuf) == KERN_SUCCESS) {
        strncpy(info.registryPath, pathBuf, sizeof(info.registryPath) - 1);
    }

    CFMutableDictionaryRef propsRef = NULL;
    if (IORegistryEntryCreateCFProperties(fb, &propsRef, kCFAllocatorDefault, 0) == KERN_SUCCESS && propsRef) {
        NSDictionary *props = (__bridge_transfer NSDictionary *)propsRef;
        NSNumber *dither = props[@"enableDither"];
        info.ditherEnabled = dither ? dither.boolValue : YES;
        NSNumber *bpc = props[@"BitsPerComponent"] ?: props[@"TransportDescription"][@"BitsPerComponent"];
        info.bitsPerComponent = bpc ? bpc.unsignedIntValue : 8;

        NSDictionary *transport = props[@"TransportDescription"];
        if ([transport isKindOfClass:[NSDictionary class]]) {
            info.laneCount = [transport[@"LaneCount"] unsignedIntValue];
            info.linkRateMbps = [transport[@"LinkRate"] unsignedIntValue];
        }
    }

    // Fallback to DPCD link status if external DP/USB-C link
    if (!CGDisplayIsBuiltin(displayID) && info.laneCount == 0) {
        uint8_t dpcdLink[4] = {0};
        if (ODHardwareReadDPCD(displayID, 0x00100, dpcdLink, 2)) {
            // 0x100 = LINK_BW_SET (in units of 270 Mbps per lane), 0x101 = LANE_COUNT_SET (lower 5 bits)
            info.linkRateMbps = (uint32_t)dpcdLink[0] * 270;
            info.laneCount = dpcdLink[1] & 0x1F;
        }
    }

    IOObjectRelease(fb);
    return info;
}

BOOL ODFramebufferSetColorRemap(CGDirectDisplayID displayID, int32_t mode) {
    io_service_t fb = ODFindFramebufferService(displayID);
    if (fb == IO_OBJECT_NULL) return NO;

    typedef kern_return_t (*OpenFn)(io_service_t, task_port_t, uint32_t, ODIOMobileFramebufferRef *);
    typedef kern_return_t (*SetRemapFn)(ODIOMobileFramebufferRef, int32_t);
    static OpenFn openFn = NULL;
    static SetRemapFn setFn = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        openFn = (OpenFn)dlsym(ODGetIOMFBHandle(), "IOMobileFramebufferOpen");
        setFn = (SetRemapFn)dlsym(ODGetIOMFBHandle(), "IOMobileFramebufferSetColorRemapMode");
    });

    BOOL ok = NO;
    if (openFn && setFn) {
        ODIOMobileFramebufferRef conn = MACH_PORT_NULL;
        if (openFn(fb, mach_task_self(), 0, &conn) == KERN_SUCCESS && conn != MACH_PORT_NULL) {
            ok = (setFn(conn, mode) == KERN_SUCCESS);
            IOServiceClose(conn);
        }
    }
    IOObjectRelease(fb);
    return ok;
}

int32_t ODFramebufferGetColorRemap(CGDirectDisplayID displayID) {
    io_service_t fb = ODFindFramebufferService(displayID);
    if (fb == IO_OBJECT_NULL) return 0;

    typedef kern_return_t (*OpenFn)(io_service_t, task_port_t, uint32_t, ODIOMobileFramebufferRef *);
    typedef kern_return_t (*GetRemapFn)(ODIOMobileFramebufferRef, int32_t *);
    static OpenFn openFn = NULL;
    static GetRemapFn getFn = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        openFn = (OpenFn)dlsym(ODGetIOMFBHandle(), "IOMobileFramebufferOpen");
        getFn = (GetRemapFn)dlsym(ODGetIOMFBHandle(), "IOMobileFramebufferGetColorRemapMode");
    });

    int32_t mode = 0;
    if (openFn && getFn) {
        ODIOMobileFramebufferRef conn = MACH_PORT_NULL;
        if (openFn(fb, mach_task_self(), 0, &conn) == KERN_SUCCESS && conn != MACH_PORT_NULL) {
            getFn(conn, &mode);
            IOServiceClose(conn);
        }
    }
    IOObjectRelease(fb);
    return mode;
}

BOOL ODFramebufferSetBoolProperty(CGDirectDisplayID displayID, NSString *propertyName, BOOL value) {
    io_service_t fb = ODFindFramebufferService(displayID);
    if (fb == IO_OBJECT_NULL) return NO;
    CFBooleanRef cfVal = value ? kCFBooleanTrue : kCFBooleanFalse;
    kern_return_t kr = IORegistryEntrySetCFProperty(fb, (__bridge CFStringRef)propertyName, cfVal);
    IOObjectRelease(fb);
    return kr == KERN_SUCCESS;
}

BOOL ODFramebufferSetIntProperty(CGDirectDisplayID displayID, NSString *propertyName, int64_t value) {
    io_service_t fb = ODFindFramebufferService(displayID);
    if (fb == IO_OBJECT_NULL) return NO;
    NSNumber *num = @(value);
    kern_return_t kr = IORegistryEntrySetCFProperty(fb, (__bridge CFStringRef)propertyName, (__bridge CFNumberRef)num);
    IOObjectRelease(fb);
    return kr == KERN_SUCCESS;
}

BOOL ODFramebufferSetGPUDithering(CGDirectDisplayID displayID, BOOL enabled) {
    return ODFramebufferSetBoolProperty(displayID, @"enableDither", enabled);
}

BOOL ODFramebufferGetGPUDithering(CGDirectDisplayID displayID, BOOL *outSupported) {
    io_service_t fb = ODFindFramebufferService(displayID);
    if (fb == IO_OBJECT_NULL) {
        if (outSupported) *outSupported = NO;
        return NO;
    }
    CFTypeRef prop = IORegistryEntryCreateCFProperty(fb, CFSTR("enableDither"), kCFAllocatorDefault, 0);
    IOObjectRelease(fb);
    if (!prop) {
        if (outSupported) *outSupported = NO;
        return YES;
    }
    if (outSupported) *outSupported = YES;
    BOOL val = YES;
    if (CFGetTypeID(prop) == CFBooleanGetTypeID()) {
        val = CFBooleanGetValue((CFBooleanRef)prop) ? YES : NO;
    }
    CFRelease(prop);
    return val;
}

// ============================================================================
// 4. DisplayServices & CoreBrightness Implementations
// ============================================================================

BOOL ODAppleCanChangeBrightness(CGDirectDisplayID displayID) {
    typedef bool (*FnType)(CGDirectDisplayID);
    static FnType fn = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        fn = (FnType)dlsym(ODGetDisplayServicesHandle(), "DisplayServicesCanChangeBrightness");
    });
    return fn ? (BOOL)fn(displayID) : NO;
}

BOOL ODAppleGetBrightness(CGDirectDisplayID displayID, float *outBrightness) {
    if (!outBrightness) return NO;
    typedef int (*FnType)(CGDirectDisplayID, float *);
    static FnType fn = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        fn = (FnType)dlsym(ODGetDisplayServicesHandle(), "DisplayServicesGetBrightness");
    });
    if (!fn) return NO;
    return fn(displayID, outBrightness) == 0;
}

BOOL ODAppleSetBrightness(CGDirectDisplayID displayID, float brightness) {
    typedef int (*FnType)(CGDirectDisplayID, float);
    static FnType fn = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        fn = (FnType)dlsym(ODGetDisplayServicesHandle(), "DisplayServicesSetBrightness");
    });
    if (!fn) return NO;
    float clamped = fminf(1.0f, fmaxf(0.0f, brightness));
    return fn(displayID, clamped) == 0;
}

BOOL ODAppleHasAutoBrightness(CGDirectDisplayID displayID) {
    typedef bool (*FnType)(CGDirectDisplayID);
    static FnType fn = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        fn = (FnType)dlsym(ODGetDisplayServicesHandle(), "DisplayServicesHasAmbientLightCompensation");
    });
    return fn ? (BOOL)fn(displayID) : NO;
}

BOOL ODAppleIsAutoBrightnessEnabled(CGDirectDisplayID displayID) {
    typedef int (*FnType)(CGDirectDisplayID, bool *);
    static FnType fn = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        fn = (FnType)dlsym(ODGetDisplayServicesHandle(), "DisplayServicesAmbientLightCompensationEnabled");
    });
    if (!fn) return NO;
    bool enabled = false;
    return (fn(displayID, &enabled) == 0) ? (BOOL)enabled : NO;
}

BOOL ODAppleSetAutoBrightnessEnabled(CGDirectDisplayID displayID, BOOL enabled) {
    typedef int (*FnType)(CGDirectDisplayID, bool);
    static FnType fn = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        fn = (FnType)dlsym(ODGetDisplayServicesHandle(), "DisplayServicesEnableAmbientLightCompensation");
    });
    if (!fn) return NO;
    return fn(displayID, enabled ? true : false) == 0;
}

// CBBlueLightClient (Night Shift)
typedef struct {
    int hour;
    int minute;
} ODCBTime;

typedef struct {
    ODCBTime fromTime;
    ODCBTime toTime;
} ODCBSchedule;

typedef struct {
    BOOL active;
    BOOL enabled;
    BOOL sunSchedulePermitted;
    int mode;
    ODCBSchedule schedule;
    unsigned long long disableFlags;
    BOOL available;
} ODCBBlueLightStatus;

@protocol ODCBBlueLightClientProto <NSObject>
+ (BOOL)supportsBlueLightReduction;
- (BOOL)getBlueLightStatus:(ODCBBlueLightStatus *)status;
- (BOOL)setEnabled:(BOOL)enabled;
- (BOOL)getStrength:(float *)strength;
- (BOOL)setStrength:(float)strength commit:(BOOL)commit;
@end

static id<ODCBBlueLightClientProto> _Nullable ODGetBlueLightClient(void) {
    ODGetCoreBrightnessHandle();
    static id<ODCBBlueLightClientProto> client = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        Class cls = NSClassFromString(@"CBBlueLightClient");
        if (cls) client = [[cls alloc] init];
    });
    return client;
}

BOOL ODNightShiftIsSupported(void) {
    ODGetCoreBrightnessHandle();
    Class cls = NSClassFromString(@"CBBlueLightClient");
    if (!cls || ![cls respondsToSelector:@selector(supportsBlueLightReduction)]) return NO;
    return [(id<ODCBBlueLightClientProto>)cls supportsBlueLightReduction];
}

BOOL ODNightShiftIsEnabled(void) {
    id<ODCBBlueLightClientProto> client = ODGetBlueLightClient();
    if (!client) return NO;
    ODCBBlueLightStatus status;
    memset(&status, 0, sizeof(status));
    if ([client getBlueLightStatus:&status]) {
        return status.enabled;
    }
    return NO;
}

BOOL ODNightShiftSetEnabled(BOOL enabled) {
    id<ODCBBlueLightClientProto> client = ODGetBlueLightClient();
    if (!client) return NO;
    return [client setEnabled:enabled];
}

float ODNightShiftGetStrength(void) {
    id<ODCBBlueLightClientProto> client = ODGetBlueLightClient();
    if (!client) return 0.5f;
    float s = 0.5f;
    [client getStrength:&s];
    return s;
}

BOOL ODNightShiftSetStrength(float strength) {
    id<ODCBBlueLightClientProto> client = ODGetBlueLightClient();
    if (!client) return NO;
    float clamped = fminf(1.0f, fmaxf(0.0f, strength));
    return [client setStrength:clamped commit:YES];
}

// CBTrueToneClient
@protocol ODCBTrueToneClientProto <NSObject>
- (BOOL)supported;
- (BOOL)available;
- (BOOL)enabled;
- (BOOL)setEnabled:(BOOL)enabled;
@end

static id<ODCBTrueToneClientProto> _Nullable ODGetTrueToneClient(void) {
    ODGetCoreBrightnessHandle();
    static id<ODCBTrueToneClientProto> client = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        Class cls = NSClassFromString(@"CBTrueToneClient");
        if (cls) client = [[cls alloc] init];
    });
    return client;
}

BOOL ODTrueToneIsSupported(void) {
    id<ODCBTrueToneClientProto> client = ODGetTrueToneClient();
    return client ? ([client supported] || [client available]) : NO;
}

BOOL ODTrueToneIsEnabled(void) {
    id<ODCBTrueToneClientProto> client = ODGetTrueToneClient();
    return client ? [client enabled] : NO;
}

BOOL ODTrueToneSetEnabled(BOOL enabled) {
    id<ODCBTrueToneClientProto> client = ODGetTrueToneClient();
    return client ? [client setEnabled:enabled] : NO;
}

// BrightnessSystemClient (ALS, Diagnostics & PROLED Apple Logo)
@protocol ODBrightnessSystemClientProto <NSObject>
- (BOOL)isAlsSupported;
- (nullable id)copyPropertyForKey:(NSString *)key;
- (BOOL)setProperty:(id)property forKey:(NSString *)key;
- (nullable id)copyPropertyForKey:(NSString *)key andDisplay:(uint64_t)display;
- (BOOL)setProperty:(id)property withKey:(NSString *)key andDisplay:(uint64_t)display;
@end

static id<ODBrightnessSystemClientProto> _Nullable ODGetBrightnessSystemClient(void) {
    ODGetCoreBrightnessHandle();
    static id<ODBrightnessSystemClientProto> client = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        Class cls = NSClassFromString(@"BrightnessSystemClient");
        if (cls) client = [[cls alloc] init];
    });
    return client;
}

NSDictionary * _Nullable ODCopyAppleBrightnessDiagnostics(CGDirectDisplayID displayID) {
    id<ODBrightnessSystemClientProto> client = ODGetBrightnessSystemClient();
    if (!client) return nil;
    NSMutableDictionary *report = [NSMutableDictionary dictionary];
    report[@"alsSupported"] = @([client isAlsSupported]);
    NSArray<NSString *> *keys = @[
        @"DisplayBrightness",
        @"DisplayBrightness2",
        @"AmbientLightSensorLux",
        @"BLControlProperty",
        @"AppleLogoBrightness"
    ];
    for (NSString *key in keys) {
        id val = [client copyPropertyForKey:key andDisplay:(uint64_t)displayID];
        if (!val) val = [client copyPropertyForKey:key];
        if (val) report[key] = val;
    }
    return report;
}

BOOL ODGetAmbientLightLux(CGDirectDisplayID displayID, float *outLux) {
    if (!outLux) return NO;
    id<ODBrightnessSystemClientProto> client = ODGetBrightnessSystemClient();
    if (!client || ![client isAlsSupported]) return NO;
    id val = [client copyPropertyForKey:@"AmbientLightSensorLux" andDisplay:(uint64_t)displayID];
    if (!val) val = [client copyPropertyForKey:@"AmbientLightSensorLux"];
    if ([val isKindOfClass:[NSNumber class]]) {
        *outLux = [(NSNumber *)val floatValue];
        return YES;
    }
    return NO;
}

BOOL ODSetAppleLogoBrightness(float normalizedBrightness) {
    id<ODBrightnessSystemClientProto> client = ODGetBrightnessSystemClient();
    if (!client) return NO;
    float clamped = fminf(1.0f, fmaxf(0.0f, normalizedBrightness));
    return [client setProperty:@(clamped) forKey:@"AppleLogoBrightness"];
}

float ODGetAppleLogoBrightness(BOOL *outSupported) {
    id<ODBrightnessSystemClientProto> client = ODGetBrightnessSystemClient();
    if (!client) {
        if (outSupported) *outSupported = NO;
        return 0.0f;
    }
    id val = [client copyPropertyForKey:@"AppleLogoBrightness"];
    if ([val isKindOfClass:[NSNumber class]]) {
        if (outSupported) *outSupported = YES;
        return [(NSNumber *)val floatValue];
    }
    if (outSupported) *outSupported = NO;
    return 0.0f;
}

// ============================================================================
// 5. Native OSD, Sidecar & Driverless CoreAudio Process Tap DSP
// ============================================================================

@protocol ODOSDManagerProto <NSObject>
+ (id)sharedManager;
- (void)showImage:(int64_t)image
      onDisplayID:(CGDirectDisplayID)displayID
         priority:(uint32_t)priority
    msecUntilFade:(uint32_t)msec
   filledChiclets:(uint32_t)filled
    totalChiclets:(uint32_t)total
           locked:(BOOL)locked;
- (void)showImage:(int64_t)image
      onDisplayID:(CGDirectDisplayID)displayID
         priority:(uint32_t)priority
    msecUntilFade:(uint32_t)msec
         withText:(NSString *)text;
@end

BOOL ODShowNativeOSD(ODNativeOSDGraphic graphic,
                     CGDirectDisplayID displayID,
                     float normalizedValue,
                     BOOL locked,
                     NSString * _Nullable customText) {
    ODGetOSDHandle();
    Class cls = NSClassFromString(@"OSDManager");
    if (!cls || ![cls respondsToSelector:@selector(sharedManager)]) return NO;
    id<ODOSDManagerProto> mgr = [(id<ODOSDManagerProto>)cls sharedManager];
    if (!mgr) return NO;

    CGDirectDisplayID target = (displayID == kCGNullDirectDisplay) ? CGMainDisplayID() : displayID;
    if (customText.length > 0 && [mgr respondsToSelector:@selector(showImage:onDisplayID:priority:msecUntilFade:withText:)]) {
        [mgr showImage:(int64_t)graphic onDisplayID:target priority:0x1F4 msecUntilFade:1200 withText:customText];
        return YES;
    }
    uint32_t total = 16;
    float clamped = fminf(1.0f, fmaxf(0.0f, normalizedValue));
    uint32_t filled = (uint32_t)lroundf(clamped * (float)total);
    [mgr showImage:(int64_t)graphic
       onDisplayID:target
          priority:0x1F4
     msecUntilFade:1200
    filledChiclets:filled
     totalChiclets:total
            locked:locked];
    return YES;
}

// SidecarCore
@protocol ODSidecarDeviceProto <NSObject>
- (NSUUID *)identifier;
- (NSString *)name;
- (NSString *)model;
@end

@protocol ODSidecarDisplayManagerProto <NSObject>
+ (BOOL)isSupported;
+ (id)sharedManager;
- (NSArray *)devices;
- (NSArray *)connectedDevices;
- (void)connectToDevice:(id)device completion:(void (^)(NSError * _Nullable error))completion;
- (void)disconnectFromDevice:(id)device completion:(void (^)(NSError * _Nullable error))completion;
@end

BOOL ODSidecarIsSupported(void) {
    ODGetSidecarHandle();
    Class cls = NSClassFromString(@"SidecarDisplayManager");
    if (!cls || ![cls respondsToSelector:@selector(isSupported)]) return NO;
    return [(id<ODSidecarDisplayManagerProto>)cls isSupported];
}

NSArray<NSDictionary<NSString *, id> *> *ODSidecarListDevices(void) {
    if (!ODSidecarIsSupported()) return @[];
    Class cls = NSClassFromString(@"SidecarDisplayManager");
    id<ODSidecarDisplayManagerProto> mgr = [(id<ODSidecarDisplayManagerProto>)cls sharedManager];
    if (!mgr) return @[];

    NSArray *all = [mgr devices] ?: @[];
    NSSet *connected = [NSSet setWithArray:([mgr connectedDevices] ?: @[])];
    NSMutableArray *result = [NSMutableArray arrayWithCapacity:all.count];
    for (id<ODSidecarDeviceProto> dev in all) {
        NSString *uuid = [[dev identifier] UUIDString] ?: @"";
        NSString *name = [dev name] ?: @"iPad";
        NSString *model = [dev model] ?: @"iPad";
        [result addObject:@{
            @"uuid": uuid,
            @"name": name,
            @"model": model,
            @"connected": @([connected containsObject:dev])
        }];
    }
    return result;
}

void ODSidecarSetConnected(NSString *identifierOrName, BOOL connect, void (^completion)(BOOL, NSString * _Nullable)) {
    if (!ODSidecarIsSupported()) {
        completion(NO, @"Sidecar is not supported on this Mac.");
        return;
    }
    Class cls = NSClassFromString(@"SidecarDisplayManager");
    id<ODSidecarDisplayManagerProto> mgr = [(id<ODSidecarDisplayManagerProto>)cls sharedManager];
    NSArray *all = [mgr devices] ?: @[];
    id targetDev = nil;
    for (id<ODSidecarDeviceProto> dev in all) {
        NSString *uuid = [[dev identifier] UUIDString];
        NSString *name = [dev name];
        if ([uuid isEqualToString:identifierOrName] ||
            [name caseInsensitiveCompare:identifierOrName] == NSOrderedSame) {
            targetDev = dev;
            break;
        }
    }
    if (!targetDev) {
        completion(NO, @"Matching Sidecar iPad device not found.");
        return;
    }
    if (connect) {
        [mgr connectToDevice:targetDev completion:^(NSError * _Nullable error) {
            completion(error == nil, error.localizedDescription);
        }];
    } else {
        [mgr disconnectFromDevice:targetDev completion:^(NSError * _Nullable error) {
            completion(error == nil, error.localizedDescription);
        }];
    }
}

// ============================================================================
// Driverless CoreAudio Tap + Lock-Free Biquad EQ & Soft-Limiter DSP
// ============================================================================

@protocol ODCATapDescriptionProto <NSObject>
- (instancetype)initExcludingProcesses:(NSArray<NSNumber *> *)processes
                          andDeviceUID:(NSString *)deviceUID
                            withStream:(NSInteger)stream;
- (void)setUUID:(NSUUID *)uuid;
- (void)setName:(NSString *)name;
- (void)setPrivate:(BOOL)isPrivate;
- (void)setMuteBehavior:(NSInteger)muteBehavior;
- (NSUUID *)UUID;
@end

typedef struct {
    double b0, b1, b2, a1, a2;
    double z1L, z2L, z1R, z2R;
} ODBiquadState;

static void ODConfigureLowShelf(ODBiquadState *bq, double fs, double f0, double gainDB) {
    double A = pow(10.0, gainDB / 40.0);
    double w0 = 2.0 * M_PI * f0 / fs;
    double cosw = cos(w0);
    double alpha = sin(w0) / 2.0 * sqrt(2.0);
    double twoSqrtAAlpha = 2.0 * sqrt(A) * alpha;
    double a0 = (A + 1.0) + (A - 1.0) * cosw + twoSqrtAAlpha;
    bq->b0 = (A * ((A + 1.0) - (A - 1.0) * cosw + twoSqrtAAlpha)) / a0;
    bq->b1 = (2.0 * A * ((A - 1.0) - (A + 1.0) * cosw)) / a0;
    bq->b2 = (A * ((A + 1.0) - (A - 1.0) * cosw - twoSqrtAAlpha)) / a0;
    bq->a1 = (-2.0 * ((A - 1.0) + (A + 1.0) * cosw)) / a0;
    bq->a2 = ((A + 1.0) + (A - 1.0) * cosw - twoSqrtAAlpha) / a0;
}

static void ODConfigurePeaking(ODBiquadState *bq, double fs, double f0, double Q, double gainDB) {
    double A = pow(10.0, gainDB / 40.0);
    double w0 = 2.0 * M_PI * f0 / fs;
    double cosw = cos(w0);
    double alpha = sin(w0) / (2.0 * Q);
    double a0 = 1.0 + alpha / A;
    bq->b0 = (1.0 + alpha * A) / a0;
    bq->b1 = (-2.0 * cosw) / a0;
    bq->b2 = (1.0 - alpha * A) / a0;
    bq->a1 = (-2.0 * cosw) / a0;
    bq->a2 = (1.0 - alpha / A) / a0;
}

static void ODConfigureHighShelf(ODBiquadState *bq, double fs, double f0, double gainDB) {
    double A = pow(10.0, gainDB / 40.0);
    double w0 = 2.0 * M_PI * f0 / fs;
    double cosw = cos(w0);
    double alpha = sin(w0) / 2.0 * sqrt(2.0);
    double twoSqrtAAlpha = 2.0 * sqrt(A) * alpha;
    double a0 = (A + 1.0) - (A - 1.0) * cosw + twoSqrtAAlpha;
    bq->b0 = (A * ((A + 1.0) + (A - 1.0) * cosw + twoSqrtAAlpha)) / a0;
    bq->b1 = (-2.0 * A * ((A - 1.0) + (A + 1.0) * cosw)) / a0;
    bq->b2 = (A * ((A + 1.0) + (A - 1.0) * cosw - twoSqrtAAlpha)) / a0;
    bq->a1 = (2.0 * ((A - 1.0) - (A + 1.0) * cosw)) / a0;
    bq->a2 = ((A + 1.0) - (A - 1.0) * cosw - twoSqrtAAlpha) / a0;
}

static inline float ODProcessBiquadSampleL(ODBiquadState *bq, float x) {
    double y = bq->b0 * x + bq->z1L;
    bq->z1L = bq->b1 * x - bq->a1 * y + bq->z2L;
    bq->z2L = bq->b2 * x - bq->a2 * y;
    return (float)y;
}

static inline float ODProcessBiquadSampleR(ODBiquadState *bq, float x) {
    double y = bq->b0 * x + bq->z1R;
    bq->z1R = bq->b1 * x - bq->a1 * y + bq->z2R;
    bq->z2R = bq->b2 * x - bq->a2 * y;
    return (float)y;
}

static inline float ODSoftLimit(float x) {
    if (x > 1.5f) return 1.0f;
    if (x < -1.5f) return -1.0f;
    if (fabsf(x) <= 0.85f) return x;
    return tanhf(x);
}

@implementation ODDriverlessAudioProcessor {
    AudioObjectID _tapObjectID;
    AudioObjectID _aggregateDeviceID;
    AudioDeviceIOProcID _ioProcID;
    _Atomic(float) _atomicVolume;
    _Atomic(bool) _atomicMuted;
    _Atomic(float) _atomicBassDB;
    _Atomic(float) _atomicMidDB;
    _Atomic(float) _atomicTrebleDB;
    ODBiquadState _bassBQ;
    ODBiquadState _midBQ;
    ODBiquadState _trebleBQ;
    double _cachedSampleRate;
    float _cachedBassDB;
    float _cachedMidDB;
    float _cachedTrebleDB;
}

+ (BOOL)isTapAPIAvailable {
    ODGetCoreAudioHandle();
    return NSClassFromString(@"CATapDescription") != nil &&
           dlsym(ODGetCoreAudioHandle(), "AudioHardwareCreateProcessTap") != NULL &&
           dlsym(ODGetCoreAudioHandle(), "AudioHardwareCreateAggregateDevice") != NULL;
}

+ (NSArray<NSDictionary<NSString *, id> *> *)listOutputAudioDevices {
    AudioObjectPropertyAddress addr = {
        kAudioHardwarePropertyDevices,
        kAudioObjectPropertyScopeGlobal,
        kAudioObjectPropertyElementMain
    };
    UInt32 dataSize = 0;
    if (AudioObjectGetPropertyDataSize(kAudioObjectSystemObject, &addr, 0, NULL, &dataSize) != noErr || dataSize == 0) {
        return @[];
    }
    UInt32 count = dataSize / sizeof(AudioDeviceID);
    AudioDeviceID *ids = (AudioDeviceID *)calloc(count, sizeof(AudioDeviceID));
    if (!ids) return @[];
    if (AudioObjectGetPropertyData(kAudioObjectSystemObject, &addr, 0, NULL, &dataSize, ids) != noErr) {
        free(ids);
        return @[];
    }

    NSMutableArray *list = [NSMutableArray array];
    for (UInt32 i = 0; i < count; i++) {
        AudioDeviceID devID = ids[i];
        AudioObjectPropertyAddress outStreamsAddr = {
            kAudioDevicePropertyStreams,
            kAudioDevicePropertyScopeOutput,
            kAudioObjectPropertyElementMain
        };
        UInt32 streamSize = 0;
        if (AudioObjectGetPropertyDataSize(devID, &outStreamsAddr, 0, NULL, &streamSize) != noErr || streamSize == 0) {
            continue;
        }

        CFStringRef uidRef = NULL;
        UInt32 propSize = sizeof(CFStringRef);
        AudioObjectPropertyAddress uidAddr = { kAudioDevicePropertyDeviceUID, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain };
        AudioObjectGetPropertyData(devID, &uidAddr, 0, NULL, &propSize, &uidRef);

        CFStringRef nameRef = NULL;
        propSize = sizeof(CFStringRef);
        AudioObjectPropertyAddress nameAddr = { kAudioObjectPropertyName, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain };
        AudioObjectGetPropertyData(devID, &nameAddr, 0, NULL, &propSize, &nameRef);

        UInt32 transportType = 0;
        propSize = sizeof(UInt32);
        AudioObjectPropertyAddress trAddr = { kAudioDevicePropertyTransportType, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain };
        AudioObjectGetPropertyData(devID, &trAddr, 0, NULL, &propSize, &transportType);

        NSString *uid = uidRef ? (__bridge_transfer NSString *)uidRef : @"";
        NSString *name = nameRef ? (__bridge_transfer NSString *)nameRef : @"Output Device";
        if (uid.length > 0 && ![uid hasPrefix:@"com.helios.tap."]) {
            [list addObject:@{
                @"deviceID": @(devID),
                @"uid": uid,
                @"name": name,
                @"isDisplayTransport": @(transportType == kAudioDeviceTransportTypeHDMI ||
                                         transportType == kAudioDeviceTransportTypeDisplayPort ||
                                         transportType == kAudioDeviceTransportTypeThunderbolt)
            }];
        }
    }
    free(ids);
    return list;
}

- (nullable instancetype)initWithTargetDeviceUID:(NSString *)deviceUID {
    if (deviceUID.length == 0) return nil;
    if ((self = [super init])) {
        _targetDeviceUID = [deviceUID copy];
        atomic_store(&_atomicVolume, 1.0f);
        atomic_store(&_atomicMuted, false);
        atomic_store(&_atomicBassDB, 0.0f);
        atomic_store(&_atomicMidDB, 0.0f);
        atomic_store(&_atomicTrebleDB, 0.0f);
        _cachedSampleRate = 0;
    }
    return self;
}

- (float)volume { return atomic_load(&_atomicVolume); }
- (void)setVolume:(float)volume { atomic_store(&_atomicVolume, fminf(2.0f, fmaxf(0.0f, volume))); }

- (BOOL)muted { return atomic_load(&_atomicMuted) ? YES : NO; }
- (void)setMuted:(BOOL)muted { atomic_store(&_atomicMuted, muted ? true : false); }

- (float)bassGainDB { return atomic_load(&_atomicBassDB); }
- (void)setBassGainDB:(float)db { atomic_store(&_atomicBassDB, fminf(12.0f, fmaxf(-12.0f, db))); }

- (float)midGainDB { return atomic_load(&_atomicMidDB); }
- (void)setMidGainDB:(float)db { atomic_store(&_atomicMidDB, fminf(12.0f, fmaxf(-12.0f, db))); }

- (float)trebleGainDB { return atomic_load(&_atomicTrebleDB); }
- (void)setTrebleGainDB:(float)db { atomic_store(&_atomicTrebleDB, fminf(12.0f, fmaxf(-12.0f, db))); }

- (void)processInterleavedStereoFloatBuffer:(float *)samples frameCount:(uint32_t)frames sampleRate:(double)sampleRate {
    if (!samples || frames == 0) return;
    bool isMuted = atomic_load(&_atomicMuted);
    float gain = atomic_load(&_atomicVolume);
    if (isMuted || gain <= 0.0001f) {
        memset(samples, 0, (size_t)frames * 2 * sizeof(float));
        return;
    }

    float bassDB = atomic_load(&_atomicBassDB);
    float midDB = atomic_load(&_atomicMidDB);
    float trebleDB = atomic_load(&_atomicTrebleDB);
    double fs = (sampleRate > 8000.0) ? sampleRate : 48000.0;

    if (fs != _cachedSampleRate || bassDB != _cachedBassDB || midDB != _cachedMidDB || trebleDB != _cachedTrebleDB) {
        ODConfigureLowShelf(&_bassBQ, fs, 100.0, bassDB);
        ODConfigurePeaking(&_midBQ, fs, 1000.0, 1.0, midDB);
        ODConfigureHighShelf(&_trebleBQ, fs, 8000.0, trebleDB);
        _cachedSampleRate = fs;
        _cachedBassDB = bassDB;
        _cachedMidDB = midDB;
        _cachedTrebleDB = trebleDB;
    }

    BOOL hasEQ = (fabsf(bassDB) > 0.05f || fabsf(midDB) > 0.05f || fabsf(trebleDB) > 0.05f);
    for (uint32_t i = 0; i < frames; i++) {
        float L = samples[i * 2] * gain;
        float R = samples[i * 2 + 1] * gain;
        if (hasEQ) {
            L = ODProcessBiquadSampleL(&_bassBQ, L);
            R = ODProcessBiquadSampleR(&_bassBQ, R);
            L = ODProcessBiquadSampleL(&_midBQ, L);
            R = ODProcessBiquadSampleR(&_midBQ, R);
            L = ODProcessBiquadSampleL(&_trebleBQ, L);
            R = ODProcessBiquadSampleR(&_trebleBQ, R);
        }
        samples[i * 2] = ODSoftLimit(L);
        samples[i * 2 + 1] = ODSoftLimit(R);
    }
}

static OSStatus ODAudioTapIOProc(AudioObjectID inDevice,
                                 const AudioTimeStamp *inNow,
                                 const AudioBufferList *inInputData,
                                 const AudioTimeStamp *inInputTime,
                                 AudioBufferList *outOutputData,
                                 const AudioTimeStamp *inOutputTime,
                                 void *inClientData) {
    ODDriverlessAudioProcessor *self = (__bridge ODDriverlessAudioProcessor *)inClientData;
    if (!self || !inInputData || !outOutputData) return noErr;

    UInt32 bufCount = MIN(inInputData->mNumberBuffers, outOutputData->mNumberBuffers);
    for (UInt32 b = 0; b < bufCount; b++) {
        const AudioBuffer *inBuf = &inInputData->mBuffers[b];
        AudioBuffer *outBuf = &outOutputData->mBuffers[b];
        if (!inBuf->mData || !outBuf->mData) continue;
        UInt32 bytes = MIN(inBuf->mDataByteSize, outBuf->mDataByteSize);
        memcpy(outBuf->mData, inBuf->mData, bytes);
        if (outBuf->mNumberChannels == 2) {
            uint32_t frames = bytes / (2 * sizeof(float));
            [self processInterleavedStereoFloatBuffer:(float *)outBuf->mData frameCount:frames sampleRate:48000.0];
        }
    }
    return noErr;
}

- (BOOL)startWithError:(NSError * _Nullable * _Nullable)outError {
    if (_isRunning) return YES;
    if (![ODDriverlessAudioProcessor isTapAPIAvailable]) {
        if (outError) {
            *outError = [NSError errorWithDomain:@"com.helios.audio"
                                            code:-1
                                        userInfo:@{NSLocalizedDescriptionKey: @"CoreAudio Process Tap API unavailable."}];
        }
        return NO;
    }

    typedef OSStatus (*CreateTapFn)(id, AudioObjectID *);
    typedef OSStatus (*CreateAggFn)(CFDictionaryRef, AudioObjectID *);
    CreateTapFn createTap = (CreateTapFn)dlsym(ODGetCoreAudioHandle(), "AudioHardwareCreateProcessTap");
    CreateAggFn createAgg = (CreateAggFn)dlsym(ODGetCoreAudioHandle(), "AudioHardwareCreateAggregateDevice");

    Class tapCls = NSClassFromString(@"CATapDescription");
    NSUUID *tapUUID = [NSUUID UUID];
    id<ODCATapDescriptionProto> tapDesc = [(id<ODCATapDescriptionProto>)[tapCls alloc]
                                           initExcludingProcesses:@[@(getpid())]
                                                     andDeviceUID:_targetDeviceUID
                                                       withStream:0];
    [tapDesc setUUID:tapUUID];
    [tapDesc setName:@"Helios Software Audio Tap"];
    [tapDesc setPrivate:YES];
    [tapDesc setMuteBehavior:2]; // CATapMutedWhenTapped

    AudioObjectID tapID = kAudioObjectUnknown;
    OSStatus status = createTap(tapDesc, &tapID);
    if (status != noErr || tapID == kAudioObjectUnknown) {
        if (outError) {
            *outError = [NSError errorWithDomain:NSOSStatusErrorDomain code:status userInfo:@{NSLocalizedDescriptionKey: @"Failed to create CoreAudio process tap."}];
        }
        return NO;
    }
    _tapObjectID = tapID;

    NSString *aggUID = [NSString stringWithFormat:@"com.helios.tap.%@", tapUUID.UUIDString];
    NSDictionary *aggDesc = @{
        @"uid": aggUID,
        @"name": @"Helios Software Audio Aggregate",
        @"private": @YES,
        @"subdevices": @[ @{ @"uid": _targetDeviceUID } ],
        @"taps": @[ @{ @"uid": tapUUID.UUIDString, @"drift": @YES } ]
    };

    AudioObjectID aggID = kAudioObjectUnknown;
    status = createAgg((__bridge CFDictionaryRef)aggDesc, &aggID);
    if (status != noErr || aggID == kAudioObjectUnknown) {
        [self stop];
        if (outError) {
            *outError = [NSError errorWithDomain:NSOSStatusErrorDomain code:status userInfo:@{NSLocalizedDescriptionKey: @"Failed to create aggregate audio device."}];
        }
        return NO;
    }
    _aggregateDeviceID = aggID;

    status = AudioDeviceCreateIOProcID(_aggregateDeviceID, ODAudioTapIOProc, (__bridge void *)self, &_ioProcID);
    if (status != noErr || !_ioProcID) {
        [self stop];
        if (outError) {
            *outError = [NSError errorWithDomain:NSOSStatusErrorDomain code:status userInfo:@{NSLocalizedDescriptionKey: @"Failed to register audio IOProc."}];
        }
        return NO;
    }

    status = AudioDeviceStart(_aggregateDeviceID, _ioProcID);
    if (status != noErr) {
        [self stop];
        if (outError) {
            *outError = [NSError errorWithDomain:NSOSStatusErrorDomain code:status userInfo:@{NSLocalizedDescriptionKey: @"Failed to start aggregate audio stream."}];
        }
        return NO;
    }

    _isRunning = YES;
    return YES;
}

- (void)stop {
    if (_aggregateDeviceID != kAudioObjectUnknown && _ioProcID != NULL) {
        AudioDeviceStop(_aggregateDeviceID, _ioProcID);
        AudioDeviceDestroyIOProcID(_aggregateDeviceID, _ioProcID);
        _ioProcID = NULL;
    }
    if (_aggregateDeviceID != kAudioObjectUnknown) {
        typedef OSStatus (*DestroyAggFn)(AudioObjectID);
        DestroyAggFn destroyAgg = (DestroyAggFn)dlsym(ODGetCoreAudioHandle(), "AudioHardwareDestroyAggregateDevice");
        if (destroyAgg) destroyAgg(_aggregateDeviceID);
        _aggregateDeviceID = kAudioObjectUnknown;
    }
    if (_tapObjectID != kAudioObjectUnknown) {
        typedef OSStatus (*DestroyTapFn)(AudioObjectID);
        DestroyTapFn destroyTap = (DestroyTapFn)dlsym(ODGetCoreAudioHandle(), "AudioHardwareDestroyProcessTap");
        if (destroyTap) destroyTap(_tapObjectID);
        _tapObjectID = kAudioObjectUnknown;
    }
    _isRunning = NO;
}

- (void)dealloc {
    [self stop];
}

@end
