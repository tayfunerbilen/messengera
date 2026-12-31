#import "EraSim.h"
#import <TargetConditionals.h>
#if TARGET_OS_OSX
#import <dlfcn.h>
#import <objc/message.h>

NSErrorDomain const EraSimErrorDomain = @"EraSim";

// These methods are in no header. A missing one becomes an exception here, and those are caught below.
#define NEED(o, s) ({ if (![(o) respondsToSelector:NSSelectorFromString(s)]) [NSException raise:@"EraSim" format:@"%@ has no %@", [(o) class], s]; NSSelectorFromString(s); })
#define GET(type, o, s) ((type (*)(id, SEL))objc_msgSend)((o), NEED((o), (s)))

static const unsigned long long booted = 3;

/// One built-in display. Folding devices have two.
@interface EraSimDisplay : NSObject
@property (nonatomic, strong) id port;
@property (nonatomic, strong) NSUUID *callbacks;
@property (nonatomic, strong, nullable) IOSurface *surface;
@property (nonatomic) BOOL isLit;
@property (nonatomic) unsigned int orientation;
@end
@implementation EraSimDisplay
- (void)read:(id)properties {
    self.isLit = GET(int, properties, @"powerState") == 1;
    self.orientation = GET(unsigned int, properties, @"uiOrientation");
}
@end

@implementation EraSimScreen {
    id _device;
    NSArray<EraSimDisplay *> *_displays;
}

- (nullable instancetype)initWithDevice:(NSString *)udid developerFolder:(NSString *)folder queue:(dispatch_queue_t)queue
                                changed:(void (^)(void))changed error:(NSError **)error {
    if (!(self = [super init])) return nil;
    EraSimError code = EraSimErrorNoPicture;
    NSString *reason;
    @try {
        _device = [self find:udid folder:folder];
        if (!_device || !self.isRunning) {
            code = EraSimErrorNotRunning;
            reason = _device ? @"the simulator is switched off" : @"there is no such simulator";
        } else {
            _displays = [self displays];
            if (_displays.count == 0) reason = @"the simulator has no display";
            for (EraSimDisplay *d in _displays) [self watch:d queue:queue changed:changed];
        }
    } @catch (NSException *e) { reason = e.reason ?: e.name; }
    if (!reason) return self;
    [self stop];
    if (error) *error = [NSError errorWithDomain:EraSimErrorDomain code:code userInfo:@{NSLocalizedDescriptionKey: reason}];
    return nil;
}

- (nullable id)find:(NSString *)udid folder:(NSString *)folder {
    if (!dlopen("/Library/Developer/PrivateFrameworks/CoreSimulator.framework/CoreSimulator", RTLD_NOW)) [NSException raise:@"EraSim" format:@"CoreSimulator cannot be loaded"];
    Class context = NSClassFromString(@"SimServiceContext");
    if (!context) [NSException raise:@"EraSim" format:@"there is no SimServiceContext"];
    NSError *error;
    id service = ((id (*)(id, SEL, id, NSError **))objc_msgSend)(context, NEED(context, @"sharedServiceContextForDeveloperDir:error:"), folder, &error);
    id set = service ? ((id (*)(id, SEL, NSError **))objc_msgSend)(service, NEED(service, @"defaultDeviceSetWithError:"), &error) : nil;
    if (!set) [NSException raise:@"EraSim" format:@"no simulators: %@", error.localizedDescription];
    for (id d in GET(NSArray *, set, @"devices")) {
        if ([GET(NSUUID *, d, @"UDID").UUIDString caseInsensitiveCompare:udid] == NSOrderedSame) return d;
    }
    return nil;
}

- (NSArray<EraSimDisplay *> *)displays {
    NSMutableArray *all = [NSMutableArray new];
    for (id p in GET(NSArray *, GET(id, _device, @"io"), @"ioPorts")) {
        if (![p respondsToSelector:NSSelectorFromString(@"descriptor")]) continue;
        id port = GET(id, p, @"descriptor");
        if (![port respondsToSelector:NSSelectorFromString(@"framebufferSurface")]) continue;
        id properties = GET(id, port, @"screenProperties");
        // The others are for a television, CarPlay and the like.
        if (GET(unsigned long long, properties, @"screenType") != 0) continue;
        EraSimDisplay *d = [EraSimDisplay new];
        d.port = port;
        [d read:properties];
        [all addObject:d];
    }
    return all;
}

- (void)watch:(EraSimDisplay *)d queue:(dispatch_queue_t)queue changed:(void (^)(void))changed {
    SEL s = NEED(d.port, @"registerScreenCallbacksWithUUID:callbackQueue:frameCallback:surfacesChangedCallback:propertiesChangedCallback:");
    NSUUID *id_ = [NSUUID UUID];
    // The port keeps the blocks.
    __weak EraSimDisplay *weak = d;
    ((void (*)(id, SEL, id, id, id, id, id))objc_msgSend)(d.port, s, id_, queue, ^{ changed(); }, ^(IOSurface *surface, IOSurface *masked) {
        weak.surface = surface;
        changed();
    }, ^(id properties) {
        @try { [weak read:properties]; } @catch (NSException *e) { return; }
        changed();
    });
    d.callbacks = id_;
    d.surface = GET(IOSurface *, d.port, @"framebufferSurface");
}

- (nullable EraSimDisplay *)display {
    for (EraSimDisplay *d in _displays) if (d.isLit && d.surface) return d;
    for (EraSimDisplay *d in _displays) if (d.surface) return d;
    return nil;
}

- (nullable IOSurface *)surface { return self.display.surface; }

- (NSInteger)turns {
    // UIInterfaceOrientation. The picture itself always stands as the device is built.
    switch (self.display.orientation) {
        case 2: return 2;
        case 3: return 1;
        case 4: return 3;
        default: return 0;
    }
}

- (BOOL)isRunning {
    @try { return GET(unsigned long long, _device, @"state") == booted; } @catch (NSException *e) { return NO; }
}

- (void)stop {
    for (EraSimDisplay *d in _displays) {
        if (!d.callbacks) continue;
        @try { ((void (*)(id, SEL, id))objc_msgSend)(d.port, NEED(d.port, @"unregisterScreenCallbacksWithUUID:"), d.callbacks); } @catch (NSException *e) {}
    }
    _displays = @[];
}
@end
#endif
