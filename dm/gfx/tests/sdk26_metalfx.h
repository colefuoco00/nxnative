// The MetalFX temporal scaler properties that nvn_mtl.m sets and only the macOS 27 SDK declares, so that it compiles against the macOS 26 SDK. Only .github/workflows/smooth-macos26.yml
// inserts it (GitHub's macOS 26 runners have no Xcode 27), for tests that need no GPU: nothing implements these properties before macOS 27, and those tests make no scaler
#pragma once
#import <MetalFX/MetalFX.h>
#include <AvailabilityMacros.h>
#if __MAC_OS_X_VERSION_MAX_ALLOWED < 270000
@interface MTLFXTemporalScalerDescriptor (DmSdk27)
@property (readwrite, nonatomic) BOOL outputResolutionMotionVectorsEnabled;
@end
@protocol DmTemporalScaler27 <MTL4FXTemporalScaler>
@property (readonly, nonatomic) MTLTextureUsage reactiveMaskTextureUsage;
@property (readwrite, nonatomic) NSUInteger colorContentOffsetX, colorContentOffsetY, depthContentOffsetX, depthContentOffsetY, motionContentOffsetX, motionContentOffsetY;
@property (readwrite, nonatomic) NSUInteger reactiveMaskContentOffsetX, reactiveMaskContentOffsetY, outputOffsetX, outputOffsetY;
@end
#define MTL4FXTemporalScaler DmTemporalScaler27
#endif
