#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

NS_ASSUME_NONNULL_BEGIN

/// One display mode. When the display is HiDPI, width/height are in points
/// (the backing store is 2x in each dimension).
@interface SFDisplayMode : NSObject
@property (nonatomic) NSUInteger width;
@property (nonatomic) NSUInteger height;
@property (nonatomic) double refreshRate;
- (instancetype)initWithWidth:(NSUInteger)width height:(NSUInteger)height refreshRate:(double)refreshRate;
@end

/// Wrapper around the private CoreGraphics `CGVirtualDisplay` class (the same
/// mechanism Sidecar uses). macOS treats the result as a real, independent
/// extended display. The display lives as long as this object is alive.
@interface SFVirtualDisplay : NSObject

/// YES if the private classes exist on this OS.
+ (BOOL)isSupported;

- (nullable instancetype)initWithName:(NSString *)name
                       maxPixelsWide:(NSUInteger)maxPixelsWide
                       maxPixelsHigh:(NSUInteger)maxPixelsHigh
                   sizeInMillimeters:(CGSize)sizeMM
                            serialNum:(uint32_t)serial
                                modes:(NSArray<SFDisplayMode *> *)modes
                                hiDPI:(BOOL)hiDPI;

/// Replace the mode list (first mode becomes the active one).
- (BOOL)applyModes:(NSArray<SFDisplayMode *> *)modes hiDPI:(BOOL)hiDPI;

@property (nonatomic, readonly) CGDirectDisplayID displayID;

@end

NS_ASSUME_NONNULL_END
