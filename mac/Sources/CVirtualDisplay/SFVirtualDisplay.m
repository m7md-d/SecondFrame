#import "SFVirtualDisplay.h"

// ---- Private CoreGraphics interfaces (reverse-engineered; see DeskPad / BetterDisplay).
// Classes are looked up at runtime with NSClassFromString so we never link
// against their (unexported) class symbols.

@interface CGVirtualDisplayMode : NSObject
@property (readonly, nonatomic) double refreshRate;
@property (readonly, nonatomic) NSUInteger width;
@property (readonly, nonatomic) NSUInteger height;
- (instancetype)initWithWidth:(NSUInteger)width height:(NSUInteger)height refreshRate:(double)refreshRate;
@end

@interface CGVirtualDisplaySettings : NSObject
@property (retain, nonatomic) NSArray *modes;
@property (nonatomic) unsigned int hiDPI;
@end

@interface CGVirtualDisplayDescriptor : NSObject
@property (retain, nonatomic) dispatch_queue_t queue;
@property (retain, nonatomic) NSString *name;
@property (nonatomic) unsigned int maxPixelsHigh;
@property (nonatomic) unsigned int maxPixelsWide;
@property (nonatomic) CGSize sizeInMillimeters;
@property (nonatomic) unsigned int serialNum;
@property (nonatomic) unsigned int productID;
@property (nonatomic) unsigned int vendorID;
@property (nonatomic) CGPoint redPrimary;
@property (nonatomic) CGPoint greenPrimary;
@property (nonatomic) CGPoint bluePrimary;
@property (nonatomic) CGPoint whitePoint;
@property (copy, nonatomic) void (^terminationHandler)(id, id);
@end

@interface CGVirtualDisplay : NSObject
@property (readonly, nonatomic) CGDirectDisplayID displayID;
- (instancetype)initWithDescriptor:(CGVirtualDisplayDescriptor *)descriptor;
- (BOOL)applySettings:(CGVirtualDisplaySettings *)settings;
@end

// ---------------------------------------------------------------------------

@implementation SFDisplayMode
- (instancetype)initWithWidth:(NSUInteger)width height:(NSUInteger)height refreshRate:(double)refreshRate {
    if ((self = [super init])) {
        _width = width;
        _height = height;
        _refreshRate = refreshRate;
    }
    return self;
}
@end

@implementation SFVirtualDisplay {
    CGVirtualDisplay *_display;
}

+ (BOOL)isSupported {
    return NSClassFromString(@"CGVirtualDisplay") != nil &&
           NSClassFromString(@"CGVirtualDisplayDescriptor") != nil &&
           NSClassFromString(@"CGVirtualDisplaySettings") != nil &&
           NSClassFromString(@"CGVirtualDisplayMode") != nil;
}

- (nullable instancetype)initWithName:(NSString *)name
                       maxPixelsWide:(NSUInteger)maxPixelsWide
                       maxPixelsHigh:(NSUInteger)maxPixelsHigh
                   sizeInMillimeters:(CGSize)sizeMM
                            serialNum:(uint32_t)serial
                                modes:(NSArray<SFDisplayMode *> *)modes
                                hiDPI:(BOOL)hiDPI {
    if (![SFVirtualDisplay isSupported]) return nil;
    if ((self = [super init])) {
        CGVirtualDisplayDescriptor *desc = [[NSClassFromString(@"CGVirtualDisplayDescriptor") alloc] init];
        desc.queue = dispatch_get_main_queue();
        desc.name = name;
        desc.maxPixelsWide = (unsigned int)maxPixelsWide;
        desc.maxPixelsHigh = (unsigned int)maxPixelsHigh;
        desc.sizeInMillimeters = sizeMM;
        desc.serialNum = serial;
        desc.productID = 0x5346;   // 'SF'
        desc.vendorID = 0x5346;
        // sRGB / Rec.709 primaries, D65 white.
        desc.redPrimary = CGPointMake(0.640, 0.330);
        desc.greenPrimary = CGPointMake(0.300, 0.600);
        desc.bluePrimary = CGPointMake(0.150, 0.060);
        desc.whitePoint = CGPointMake(0.3127, 0.3290);
        desc.terminationHandler = ^(id a, id b) {
            NSLog(@"[SecondFrame] virtual display terminated by the system");
        };

        _display = [[NSClassFromString(@"CGVirtualDisplay") alloc] initWithDescriptor:desc];
        if (_display == nil || _display.displayID == 0) return nil;
        if (![self applyModes:modes hiDPI:hiDPI]) return nil;
    }
    return self;
}

- (BOOL)applyModes:(NSArray<SFDisplayMode *> *)modes hiDPI:(BOOL)hiDPI {
    CGVirtualDisplaySettings *settings = [[NSClassFromString(@"CGVirtualDisplaySettings") alloc] init];
    settings.hiDPI = hiDPI ? 1 : 0;
    NSMutableArray *cgModes = [NSMutableArray arrayWithCapacity:modes.count];
    Class modeClass = NSClassFromString(@"CGVirtualDisplayMode");
    for (SFDisplayMode *m in modes) {
        [cgModes addObject:[[modeClass alloc] initWithWidth:m.width height:m.height refreshRate:m.refreshRate]];
    }
    settings.modes = cgModes;
    return [_display applySettings:settings];
}

- (CGDirectDisplayID)displayID {
    return _display.displayID;
}

@end
