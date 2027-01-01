#import "EraSimPrivate.h"
#if TARGET_OS_OSX

NSErrorDomain const EraSimErrorDomain = @"EraSim";

static const unsigned long long booted = 3;

@implementation EraSimDisplay
- (void)read:(id)properties {
    self.isLit = GET(int, properties, @"powerState") == 1;
    self.orientation = GET(unsigned int, properties, @"uiOrientation");
}

- (NSInteger)turns {
    // The simulator's own numbers: 3 is what UIKit calls landscape left. The picture itself always stands as the device is built.
    switch (self.orientation) {
        case 2: return 2;
        case 3: return 1;
        case 4: return 3;
        default: return 0;
    }
}
@end

id EraSimFind(NSString *udid, NSString *folder) {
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

BOOL EraSimIsBooted(id device) { return GET(unsigned long long, device, @"state") == booted; }

NSArray<EraSimDisplay *> *EraSimDisplays(id device) {
    NSMutableArray *all = [NSMutableArray new];
    for (id p in GET(NSArray *, GET(id, device, @"io"), @"ioPorts")) {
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

/// No point of it is anything but black.
static BOOL isBlack(IOSurface *s) {
    uint32_t colours;
    switch (s.pixelFormat) {
        case 'BGRA': colours = 0x00FFFFFF; break;
        case 'l10r': case 'w30r': colours = 0x3FFFFFFF; break;
        default: return NO;
    }
    if (s.bytesPerElement != 4 || [s lockWithOptions:kIOSurfaceLockReadOnly seed:nil] != 0) return NO;
    BOOL found = NO;
    const uint8_t *base = s.baseAddress;
    // Close enough for the letters of an app that is black itself.
    for (NSInteger y = 0; y < s.height && !found; y += 6) {
        const uint32_t *row = (const uint32_t *)(base + y * s.bytesPerRow);
        for (NSInteger x = (y / 6) % 5; x < s.width; x += 5) if (row[x] & colours) { found = YES; break; }
    }
    [s unlockWithOptions:kIOSurfaceLockReadOnly seed:nil];
    return !found;
}

NSInteger EraSimLitSurface(NSArray<IOSurface *> *surfaces, NSInteger before) {
    // An app may be black itself: then it stays as it was.
    if (surfaces.count < 2 || !isBlack(surfaces[before])) return before;
    for (NSInteger i = 0; i < surfaces.count; i++) if (i != before && !isBlack(surfaces[i])) return i;
    return before;
}

EraSimDisplay *EraSimLit(NSArray<EraSimDisplay *> *displays, EraSimDisplay *before) {
    NSMutableArray<EraSimDisplay *> *able = [NSMutableArray new];
    for (EraSimDisplay *d in displays) if (d.isLit && d.surface) [able addObject:d];
    if (able.count == 0) for (EraSimDisplay *d in displays) if (d.surface) [able addObject:d];
    if (able.count == 0) return nil;
    NSMutableArray<IOSurface *> *surfaces = [NSMutableArray new];
    for (EraSimDisplay *d in able) { IOSurface *s = d.surface; if (!s) return able.firstObject; [surfaces addObject:s]; }
    NSUInteger old = before ? [able indexOfObject:before] : NSNotFound;
    return able[EraSimLitSurface(surfaces, old == NSNotFound ? 0 : old)];
}

@implementation EraSimScreen {
    id _device;
    NSArray<EraSimDisplay *> *_displays;
    EraSimDisplay *_lit;
}

- (nullable instancetype)initWithDevice:(NSString *)udid developerFolder:(NSString *)folder queue:(dispatch_queue_t)queue
                                changed:(void (^)(void))changed error:(NSError **)error {
    if (!(self = [super init])) return nil;
    EraSimError code = EraSimErrorNoPicture;
    NSString *reason;
    @try {
        _device = EraSimFind(udid, folder);
        if (!_device || !self.isRunning) {
            code = EraSimErrorNotRunning;
            reason = _device ? @"the simulator is switched off" : @"there is no such simulator";
        } else {
            _displays = EraSimDisplays(_device);
            if (_displays.count == 0) reason = @"the simulator has no display";
            for (EraSimDisplay *d in _displays) [self watch:d queue:queue changed:changed];
        }
    } @catch (NSException *e) { reason = e.reason ?: e.name; }
    if (!reason) return self;
    [self stop];
    if (error) *error = [NSError errorWithDomain:EraSimErrorDomain code:code userInfo:@{NSLocalizedDescriptionKey: reason}];
    return nil;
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

- (nullable IOSurface *)surface {
    _lit = EraSimLit(_displays, _lit);
    return _lit.surface;
}

- (NSInteger)turns { return _lit.turns; }

- (BOOL)isRunning {
    @try { return EraSimIsBooted(_device); } @catch (NSException *e) { return NO; }
}

- (void)stop {
    for (EraSimDisplay *d in _displays) {
        if (!d.callbacks) continue;
        @try { ((void (*)(id, SEL, id))objc_msgSend)(d.port, NEED(d.port, @"unregisterScreenCallbacksWithUUID:"), d.callbacks); } @catch (NSException *e) {}
    }
    _displays = @[];
    _lit = nil;
}
@end
#endif
