#pragma once

#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <CoreAudio/CoreAudio.h>
#import <IOKit/IOKitLib.h>

NS_ASSUME_NONNULL_BEGIN

// ============================================================================
// 1. SkyLight / CoreGraphics / CoreDisplay Private SPI Wrappers
// ============================================================================

/// Soft-connect or soft-disconnect a physical/virtual display inside a CGDisplayConfigRef transaction.
CGError ODConfigureDisplayEnabled(CGDisplayConfigRef config, CGDirectDisplayID displayID, BOOL enabled);

/// Query all known display IDs from WindowServer, including soft-disconnected displays.
CGError ODGetAllWindowServerDisplays(CGDirectDisplayID *outDisplays, uint32_t maxDisplays, uint32_t *outCount);

/// Select a specific IODisplayModeID / mode number inside a CGDisplayConfigRef transaction.
CGError ODConfigureDisplayModeNumber(CGDisplayConfigRef config, CGDirectDisplayID displayID, int32_t modeNumber);

/// Display rotation (0, 90, 180, 270).
CGError ODSetDisplayRotation(CGDirectDisplayID displayID, int32_t angleDegrees);

/// HDR status & switching via SkyLight.
BOOL ODDisplaySupportsHDR(CGDirectDisplayID displayID);
BOOL ODDisplayIsHDREnabled(CGDirectDisplayID displayID);
CGError ODDisplaySetHDREnabled(CGDirectDisplayID displayID, BOOL enabled);

/// Underscan (0.0 = no underscan, 1.0 = max underscan).
CGError ODDisplaySetUnderscan(CGDirectDisplayID displayID, float underscan);

/// VRR & ProMotion mode inspection.
BOOL ODIsDisplayModeProMotion(CGDirectDisplayID displayID, int32_t modeNumber);
BOOL ODIsDisplayModeVRR(CGDirectDisplayID displayID, int32_t modeNumber);
double ODGetDisplayModeMinRefreshRate(CGDirectDisplayID displayID, int32_t modeNumber);

/// Apple XDR Preset enumeration & selection.
int32_t ODDisplayGetPresetCount(CGDirectDisplayID displayID);
int32_t ODDisplayGetActivePresetIndex(CGDirectDisplayID displayID);
BOOL ODDisplaySetActivePresetIndex(CGDirectDisplayID displayID, int32_t index);
NSDictionary * _Nullable ODDisplayCopyPresetInfo(CGDirectDisplayID displayID, int32_t index);

/// CoreDisplay info dictionary (localized display names, raw EDID, luminance limits).
NSDictionary * _Nullable ODCopyCoreDisplayInfoDictionary(CGDirectDisplayID displayID);

/// System Dark Mode toggle via SkyLight.
BOOL ODGetSystemDarkMode(void);
void ODSetSystemDarkMode(BOOL dark);

/// Capture a single NSWindow (by windowNumber) at native Retina backing resolution via WindowServer.
CGImageRef _Nullable ODCaptureWindowRetinaImage(uint32_t windowNumber);

/// Declare local user activity via IOKit power management so sleeping displays wake up immediately during BlackoutGuard recovery.
BOOL ODWakeLocalDisplayActivity(void);

// ============================================================================
// 2. Virtual Display Wrapper (CGVirtualDisplay*)
// ============================================================================

@interface ODVirtualModeSpec : NSObject
@property (nonatomic, assign) uint32_t width;
@property (nonatomic, assign) uint32_t height;
@property (nonatomic, assign) double refreshRate;
- (instancetype)initWithWidth:(uint32_t)width height:(uint32_t)height refreshRate:(double)refreshRate;
@end

@interface ODVirtualDisplayInstance : NSObject
@property (nonatomic, readonly) CGDirectDisplayID displayID;
@property (nonatomic, readonly, copy) NSString *name;
@property (nonatomic, readonly) uint32_t vendorID;
@property (nonatomic, readonly) uint32_t productID;
@property (nonatomic, readonly) uint32_t serialNum;

+ (BOOL)isSupported;

- (nullable instancetype)initWithName:(NSString *)name
                             vendorID:(uint32_t)vendorID
                            productID:(uint32_t)productID
                            serialNum:(uint32_t)serialNum
                    sizeInMillimeters:(CGSize)sizeMM
                        maxPixelsWide:(uint32_t)maxWide
                        maxPixelsHigh:(uint32_t)maxHigh
                                hiDPI:(BOOL)hiDPI
                             rotation:(uint32_t)rotation
                                modes:(NSArray<ODVirtualModeSpec *> *)modes;

- (BOOL)updateModes:(NSArray<ODVirtualModeSpec *> *)modes
              hiDPI:(BOOL)hiDPI
           rotation:(uint32_t)rotation;
@end

// ============================================================================
// 3. Apple Silicon Hardware I2C (DDC/CI), DPCD (HDMI-CEC / DSC), EDID & IOMFB
// ============================================================================

typedef struct {
    BOOL available;
    uint32_t vendorID;
    uint32_t productID;
    uint32_t serialNumber;
    uint32_t laneCount;
    uint32_t linkRateMbps;
    uint32_t bitsPerComponent;
    uint32_t colorEncoding; // 0=RGB, 1=YCbCr444, 2=YCbCr422, 3=YCbCr420
    uint32_t dynamicRange;  // 0=Full/SDR, 1=Limited, 2=HDR10
    BOOL ditherEnabled;
    char registryPath[512];
} ODHardwareLinkInfo;

/// Read hardware EDID via IOAVService I2C channel for an external display.
NSData * _Nullable ODHardwareReadI2CEDID(CGDirectDisplayID displayID);

/// Apply or restore volatile in-memory custom EDID on Apple Silicon (no reboot required).
BOOL ODHardwareSetVolatileEDID(CGDirectDisplayID displayID, NSData * _Nullable edidData);

/// Perform DDC/CI I2C write (standard 0x37/0x51 or alternate 0x37/0x50 addressing).
BOOL ODHardwareDDCWrite(CGDirectDisplayID displayID,
                        const uint8_t *payload,
                        uint32_t length,
                        BOOL useAlternateAddress);

/// Perform DDC/CI I2C read from 0x37.
BOOL ODHardwareDDCRead(CGDirectDisplayID displayID,
                       uint8_t subAddress,
                       uint8_t *outBuffer,
                       uint32_t length);

/// Read raw DisplayPort Configuration Data (DPCD) registers via AUX channel.
BOOL ODHardwareReadDPCD(CGDirectDisplayID displayID,
                        uint32_t startAddress,
                        uint8_t *outBuffer,
                        uint32_t length);

/// Write DisplayPort Configuration Data (DPCD) registers via AUX channel (CEC tunneling, VMM7100 reset).
BOOL ODHardwareWriteDPCD(CGDirectDisplayID displayID,
                         uint32_t startAddress,
                         const uint8_t *buffer,
                         uint32_t length);

/// Query low-level Apple Silicon framebuffer & link diagnostics.
ODHardwareLinkInfo ODHardwareGetLinkInfo(CGDirectDisplayID displayID);

/// Set Apple Silicon framebuffer hardware color remap mode:
/// 0 = Standard, 1 = Inverted, 2 = Grayscale (E-Ink), 3 = Inverted Grayscale.
BOOL ODFramebufferSetColorRemap(CGDirectDisplayID displayID, int32_t mode);
int32_t ODFramebufferGetColorRemap(CGDirectDisplayID displayID);

/// Enable or disable Apple Silicon GPU temporal dithering ("enableDither" on IOMobileFramebufferShim).
BOOL ODFramebufferSetGPUDithering(CGDirectDisplayID displayID, BOOL enabled);
BOOL ODFramebufferGetGPUDithering(CGDirectDisplayID displayID, BOOL *outSupported);

/// Read/write generic boolean or integer property on IOMobileFramebufferShim.
BOOL ODFramebufferSetBoolProperty(CGDirectDisplayID displayID, NSString *propertyName, BOOL value);
BOOL ODFramebufferSetIntProperty(CGDirectDisplayID displayID, NSString *propertyName, int64_t value);

// ============================================================================
// 4. DisplayServices & CoreBrightness (Brightness, Night Shift, True Tone, Logo)
// ============================================================================

BOOL ODAppleCanChangeBrightness(CGDirectDisplayID displayID);
BOOL ODAppleGetBrightness(CGDirectDisplayID displayID, float *outBrightness);
BOOL ODAppleSetBrightness(CGDirectDisplayID displayID, float brightness);

BOOL ODAppleHasAutoBrightness(CGDirectDisplayID displayID);
BOOL ODAppleIsAutoBrightnessEnabled(CGDirectDisplayID displayID);
BOOL ODAppleSetAutoBrightnessEnabled(CGDirectDisplayID displayID, BOOL enabled);

/// Night Shift (CBBlueLightClient)
BOOL ODNightShiftIsSupported(void);
BOOL ODNightShiftIsEnabled(void);
BOOL ODNightShiftSetEnabled(BOOL enabled);
float ODNightShiftGetStrength(void);
BOOL ODNightShiftSetStrength(float strength);

/// True Tone (CBTrueToneClient)
BOOL ODTrueToneIsSupported(void);
BOOL ODTrueToneIsEnabled(void);
BOOL ODTrueToneSetEnabled(BOOL enabled);

/// Ambient Light Sensor & Apple Brightness Diagnostics / PROLED Apple Logo Control
NSDictionary * _Nullable ODCopyAppleBrightnessDiagnostics(CGDirectDisplayID displayID);
BOOL ODGetAmbientLightLux(CGDirectDisplayID displayID, float *outLux);
BOOL ODSetAppleLogoBrightness(float normalizedBrightness);
float ODGetAppleLogoBrightness(BOOL *outSupported);

// ============================================================================
// 5. Native OSD, Sidecar & Driverless CoreAudio Process Tap DSP
// ============================================================================

typedef NS_ENUM(int64_t, ODNativeOSDGraphic) {
    ODNativeOSDGraphicBrightness = 1,
    ODNativeOSDGraphicVolume = 3,
    ODNativeOSDGraphicMute = 4,
    ODNativeOSDGraphicEject = 6
};

/// Show native macOS translucent HUD via OSD.framework.
BOOL ODShowNativeOSD(ODNativeOSDGraphic graphic,
                     CGDirectDisplayID displayID,
                     float normalizedValue,
                     BOOL locked,
                     NSString * _Nullable customText);

/// Sidecar wireless iPad display management via SidecarCore.framework.
BOOL ODSidecarIsSupported(void);
NSArray<NSDictionary<NSString *, id> *> *ODSidecarListDevices(void);
void ODSidecarSetConnected(NSString *identifierOrName, BOOL connect, void (^completion)(BOOL success, NSString * _Nullable error));

/// Driverless Software Audio Volume & 3-Band EQ Tap via macOS 14.2+ CATapDescription.
@interface ODDriverlessAudioProcessor : NSObject
@property (nonatomic, readonly, copy) NSString *targetDeviceUID;
@property (nonatomic, readonly) BOOL isRunning;
@property (nonatomic, assign) float volume;     // 0.0 ... 2.0 (1.0 = unity gain)
@property (nonatomic, assign) BOOL muted;
@property (nonatomic, assign) float bassGainDB;   // -12.0 ... +12.0 dB (100 Hz low-shelf)
@property (nonatomic, assign) float midGainDB;    // -12.0 ... +12.0 dB (1000 Hz peaking)
@property (nonatomic, assign) float trebleGainDB; // -12.0 ... +12.0 dB (8000 Hz high-shelf)

+ (BOOL)isTapAPIAvailable;
+ (NSArray<NSDictionary<NSString *, id> *> *)listOutputAudioDevices;

- (nullable instancetype)initWithTargetDeviceUID:(NSString *)deviceUID;
- (BOOL)startWithError:(NSError * _Nullable * _Nullable)outError;
- (void)stop;
/// Pure in-memory DSP render helper exposed for deterministic unit testing of gain/mute/EQ/limiter!
- (void)processInterleavedStereoFloatBuffer:(float *)samples frameCount:(uint32_t)frames sampleRate:(double)sampleRate;
@end

NS_ASSUME_NONNULL_END
