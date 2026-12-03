#import "VirtualDisplayHost.h"
#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#include <unistd.h>

// Declarations for the WindowServer virtual-display objects on build 26B131.
@interface QFVirtualDescriptor : NSObject
@property(nonatomic) unsigned vendorID, productID, serialNum, serialNumber, maxPixelsWide, maxPixelsHigh;
@property(nonatomic, copy) NSString *name;
@property(nonatomic, strong) dispatch_queue_t queue;
@property(nonatomic) CGSize sizeInMillimeters;
@property(nonatomic) CGPoint redPrimary, greenPrimary, bluePrimary, whitePoint;
@end

@interface QFVirtualSettings : NSObject
@property(nonatomic) unsigned hiDPI;
@property(nonatomic, copy) NSArray *modes;
@end

@interface QFVirtualMode : NSObject
- (instancetype)initWithWidth:(unsigned)width height:(unsigned)height refreshRate:(double)rate;
@end

@interface QFVirtualDisplay : NSObject
@property(readonly, nonatomic) unsigned displayID;
- (instancetype)initWithDescriptor:(id)descriptor;
- (BOOL)applySettings:(id)settings;
@end

int QuietFacetRunVirtualDisplayHost(uint32_t width, uint32_t height) {
    if (width < 640 || width > 1920 || height < 480 || height > 1080) return 2;
    @autoreleasepool {
        if (![NSProcessInfo.processInfo.operatingSystemVersionString containsString:@"26B131"]) return 2;
        QFVirtualDescriptor *descriptor = [NSClassFromString(@"CGVirtualDisplayDescriptor") new];
        QFVirtualSettings *settings = [NSClassFromString(@"CGVirtualDisplaySettings") new];
        if (!descriptor || !settings) return 3;
        descriptor.name = @"QuietFacet HiDPI";
        descriptor.queue = dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0);
        descriptor.vendorID = 0x5171;
        descriptor.productID = 1;
        // A display of the same size can reuse its ColorSync profile across sessions.
        descriptor.serialNum = (width << 16) | height;
        descriptor.serialNumber = descriptor.serialNum;
        descriptor.maxPixelsWide = 2 * width;
        descriptor.maxPixelsHigh = 2 * height;
        descriptor.sizeInMillimeters = CGSizeMake(width / 3.0, height / 3.0);
        descriptor.redPrimary = CGPointMake(0.64, 0.33);
        descriptor.greenPrimary = CGPointMake(0.30, 0.60);
        descriptor.bluePrimary = CGPointMake(0.15, 0.06);
        descriptor.whitePoint = CGPointMake(0.3127, 0.3290);

        QFVirtualDisplay *display = [[NSClassFromString(@"CGVirtualDisplay") alloc] initWithDescriptor:descriptor];
        QFVirtualMode *mode = [[NSClassFromString(@"CGVirtualDisplayMode") alloc] initWithWidth:width height:height refreshRate:75];
        if (!display || !mode) return 3;
        settings.hiDPI = 1;
        settings.modes = @[mode];
        if (![display applySettings:settings] || display.displayID == 0) return 3;

        // A dedicated pipe seals the display's lifetime to the parent process.
        dispatch_source_t parent = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, STDIN_FILENO, 0, dispatch_get_main_queue());
        dispatch_source_set_event_handler(parent, ^{
            char value;
            if (read(STDIN_FILENO, &value, 1) <= 0) exit(0);
            (void)display.displayID;
        });
        dispatch_resume(parent);
        uint32_t id = display.displayID;
        if (write(STDOUT_FILENO, &id, sizeof(id)) != sizeof(id)) return 4;
        dispatch_main();
    }
}
