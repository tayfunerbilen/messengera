#import "EraSimPrivate.h"
#if TARGET_OS_OSX
#import <AppKit/NSAccessibility.h>
// The elements of the translator answer to the old calls.
#pragma clang diagnostic ignored "-Wdeprecated-declarations"

/// Longer than that nobody waits for an app that hangs, for example in the debugger.
static const NSTimeInterval readPatience = 1.5;
static const NSInteger mostElements = 1200, mostProbes = 40;

@interface EraSimElement ()
@property (nonatomic, strong) id handle;
@property (nonatomic, readwrite) NSString *role, *subrole, *label, *value, *placeholder, *identifier;
@property (nonatomic, readwrite) CGRect frame;
@property (nonatomic, readwrite) CGPoint point;
@property (nonatomic, readwrite) BOOL isEnabled, isFocused, canScroll;
@property (nonatomic, readwrite) NSArray<EraSimElement *> *children;
@end
@implementation EraSimElement
@end

/// The translator asks its questions through this. It knows it only weakly, and there is one for the whole process.
@interface EraSimBridge : NSObject
@property (nonatomic, weak) EraSimHands *hands;
@end

typedef void *(*TouchMessage)(CGPoint *, CGPoint *, uint32_t, uint64_t, CGSize, uint64_t);
typedef void *(*KeyMessage)(uint32_t, uint32_t, uint32_t, uint32_t);

@interface EraSimHands ()
- (nullable id)ask:(id)request;
@end

@implementation EraSimBridge
- (id)accessibilityTranslationDelegateBridgeCallbackWithToken:(id)token {
    EraSimHands *hands = self.hands;
    return ^id(id request) { return [hands ask:request]; };
}
- (CGRect)accessibilityTranslationConvertPlatformFrameToSystem:(CGRect)frame withToken:(id)token { return frame; }
- (id)accessibilityTranslationRootParentWithToken:(id)token { return nil; }
@end

@implementation EraSimHands {
    id _device, _client, _translator;
    EraSimBridge *_bridge;
    NSArray<EraSimDisplay *> *_displays;
    TouchMessage _touch;
    KeyMessage _key;
    Class _clientClass;
    CGFloat _scale;
    dispatch_queue_t _answers;
    NSString *_token;
    NSDate *_end;
    NSInteger _count, _probes;
    // The screen that is lit, as `measure` found it.
    EraSimDisplay *_lit;
    CGSize _built, _size;
    NSInteger _turns;
    uint32_t _number;
}

- (nullable instancetype)initWithDevice:(NSString *)udid developerFolder:(NSString *)folder error:(NSError **)error {
    if (!(self = [super init])) return nil;
    EraSimError code = EraSimErrorNoHands;
    NSString *reason;
    @try {
        _answers = dispatch_queue_create("sim.answers", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_CONCURRENT, QOS_CLASS_USER_INTERACTIVE, 0));
        _device = EraSimFind(udid, folder);
        if (!_device || !EraSimIsBooted(_device)) {
            code = EraSimErrorNotRunning;
            reason = @"the simulator is switched off";
        } else {
            _displays = EraSimDisplays(_device);
            _scale = GET(float, GET(id, _device, @"deviceType"), @"mainScreenScale");
            if (_displays.count == 0 || _scale <= 0) reason = @"the simulator has no display";
            else { [self connect:folder]; [self listen]; }
        }
    } @catch (NSException *e) { reason = e.reason ?: e.name; }
    if (!reason) return self;
    if (error) *error = [NSError errorWithDomain:EraSimErrorDomain code:code userInfo:@{NSLocalizedDescriptionKey: reason}];
    return nil;
}

/// The finger.
- (void)connect:(NSString *)folder {
    void *kit = NULL;
    // Since Xcode 27 and before it.
    for (NSString *place in @[@"../SharedFrameworks", @"Library/PrivateFrameworks"]) {
        NSString *path = [[folder stringByAppendingPathComponent:place] stringByAppendingPathComponent:@"SimulatorKit.framework/SimulatorKit"].stringByStandardizingPath;
        if (!kit) kit = dlopen(path.fileSystemRepresentation, RTLD_NOW);
    }
    if (!kit) [NSException raise:@"EraSim" format:@"SimulatorKit cannot be loaded"];
    _touch = (TouchMessage)dlsym(kit, "IndigoHIDMessageForMouseNSEvent");
    // Without keys there is still the finger.
    _key = (KeyMessage)dlsym(kit, "IndigoHIDMessageForHIDArbitrary");
    _clientClass = NSClassFromString(@"SimulatorKit.SimDeviceLegacyHIDClient");
    if (!_touch || !_clientClass) [NSException raise:@"EraSim" format:@"SimulatorKit has no touches"];
    if (![_clientClass instancesRespondToSelector:NSSelectorFromString(@"initWithDevice:error:")]) [NSException raise:@"EraSim" format:@"the touches start in another way"];
    [self reconnect];
}

- (void)reconnect {
    NSError *error;
    _client = ((id (*)(id, SEL, id, NSError **))objc_msgSend)([_clientClass alloc], NSSelectorFromString(@"initWithDevice:error:"), _device, &error);
    if (!_client) [NSException raise:@"EraSim" format:@"no touches: %@", error.localizedDescription];
    NEED(_client, @"sendWithMessage:freeWhenDone:completionQueue:completion:");
}

/// The screen reader.
- (void)listen {
    NEED(_device, @"sendAccessibilityRequestAsync:completionQueue:completionHandler:");
    if (!dlopen("/System/Library/PrivateFrameworks/AccessibilityPlatformTranslation.framework/AccessibilityPlatformTranslation", RTLD_NOW)) [NSException raise:@"EraSim" format:@"the screen reader cannot be loaded"];
    Class translator = NSClassFromString(@"AXPTranslator");
    if (!translator) [NSException raise:@"EraSim" format:@"there is no AXPTranslator"];
    _translator = GET(id, translator, @"sharedInstance");
    _bridge = [EraSimBridge new];
    _bridge.hands = self;
    ((void (*)(id, SEL, id))objc_msgSend)(_translator, NEED(_translator, @"setBridgeTokenDelegate:"), _bridge);
    ((void (*)(id, SEL, BOOL))objc_msgSend)(_translator, NEED(_translator, @"setSupportsDelegateTokens:"), YES);
    ((void (*)(id, SEL, BOOL))objc_msgSend)(_translator, NEED(_translator, @"setAccessibilityEnabled:"), YES);
    NEED(_translator, @"frontmostApplicationWithDisplayId:bridgeDelegateToken:");
    NEED(_translator, @"objectAtPoint:displayId:bridgeDelegateToken:");
    NEED(_translator, @"macPlatformElementFromTranslation:");
}

/// Runs on whatever thread the translator asks on, which waits. An app that hangs costs the patience of one reading, not that of every question.
- (nullable id)ask:(id)request {
    NSTimeInterval left = _end.timeIntervalSinceNow;
    if (left <= 0) return [self silence];
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    __block id answer;
    ((void (*)(id, SEL, id, id, id))objc_msgSend)(_device, NSSelectorFromString(@"sendAccessibilityRequestAsync:completionQueue:completionHandler:"), request, _answers, ^(id r) {
        answer = r;
        dispatch_semaphore_signal(done);
    });
    // A late answer must not be read while it is written, so it is left alone.
    if (dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(left * NSEC_PER_SEC)))) return [self silence];
    return answer;
}

- (nullable id)silence {
    Class c = NSClassFromString(@"AXPTranslatorResponse");
    SEL s = NSSelectorFromString(@"emptyResponse");
    return [c respondsToSelector:s] ? ((id (*)(id, SEL))objc_msgSend)(c, s) : nil;
}

// MARK: The screen

/// Looks which one is lit and how it stands: a folding device changes it, and every device can be turned. That is a question to another process, so not for every point.
- (void)measure {
    for (EraSimDisplay *d in _displays) {
        [d read:GET(id, d.port, @"screenProperties")];
        if (_displays.count > 1) d.surface = GET(IOSurface *, d.port, @"framebufferSurface");
    }
    EraSimDisplay *lit = _lit = _displays.count > 1 ? EraSimLit(_displays, _lit) ?: _displays.firstObject : _displays.firstObject;
    id properties = GET(id, lit.port, @"screenProperties");
    CGSize s = GET(CGSize, properties, @"pixelSize");
    _built = CGSizeMake(s.width / _scale, s.height / _scale);
    _number = GET(unsigned int, properties, @"screenID");
    _turns = lit.turns;
    _size = _turns % 2 ? CGSizeMake(_built.height, _built.width) : _built;
}

- (CGSize)measuredSize {
    @try { [self measure]; return _size; } @catch (NSException *x) { return CGSizeZero; }
}

/// Touches and the questions what lies at a point go by the device as it is built, everything else by the upright screen.
- (CGPoint)built:(CGPoint)p {
    switch (_turns) {
        case 1: return CGPointMake(p.y, _built.height - p.x);
        case 2: return CGPointMake(_built.width - p.x, _built.height - p.y);
        case 3: return CGPointMake(_built.width - p.y, p.x);
        default: return p;
    }
}

// MARK: Reading

- (void)begin {
    _token = NSUUID.UUID.UUIDString;
    _end = [NSDate dateWithTimeIntervalSinceNow:readPatience];
    _count = 0;
    _probes = 0;
}

- (nullable EraSimElement *)read {
    @try {
        [self begin];
        [self measure];
        id app = [self front];
        if (!app) return nil;
        _process = GET(int, app, @"pid");
        EraSimElement *e = [self elementFrom:app isShort:NO];
        if (e) [self fill:e depth:0];
        // Half a screen would look as if the rest were gone.
        return _end.timeIntervalSinceNow > 0 ? e : nil;
    } @catch (NSException *x) { return nil; }
}

- (nullable id)front {
    SEL s = NSSelectorFromString(@"frontmostApplicationWithDisplayId:bridgeDelegateToken:");
    id app = ((id (*)(id, SEL, uint32_t, id))objc_msgSend)(_translator, s, _number, _token);
    // Zero is whichever is the main one.
    return app ?: ((id (*)(id, SEL, uint32_t, id))objc_msgSend)(_translator, s, 0, _token);
}

- (nullable EraSimElement *)elementAt:(CGPoint)point {
    @try {
        if (!_token || _end.timeIntervalSinceNow <= 0) [self begin];
        return [self elementAt:point isShort:YES];
    } @catch (NSException *x) { return nil; }
}

- (nullable EraSimElement *)wholeElementAt:(CGPoint)point {
    @try {
        [self begin];
        return [self elementAt:point isShort:NO];
    } @catch (NSException *x) { return nil; }
}

- (nullable EraSimElement *)elementAt:(CGPoint)point isShort:(BOOL)isShort {
    CGPoint p = [self built:point];
    id t = ((id (*)(id, SEL, CGPoint, uint32_t, id))objc_msgSend)(_translator, NSSelectorFromString(@"objectAtPoint:displayId:bridgeDelegateToken:"), p, _number, _token);
    return t ? [self elementFrom:t isShort:isShort] : nil;
}

- (nullable EraSimElement *)elementFrom:(id)translation isShort:(BOOL)isShort {
    ((void (*)(id, SEL, id))objc_msgSend)(translation, NEED(translation, @"setBridgeDelegateToken:"), _token);
    id handle = ((id (*)(id, SEL, id))objc_msgSend)(_translator, NSSelectorFromString(@"macPlatformElementFromTranslation:"), translation);
    return handle ? [self describe:handle isShort:isShort] : nil;
}

static NSString *text(id v) {
    if ([v isKindOfClass:NSAttributedString.class]) v = [v string];
    return [v isKindOfClass:NSString.class] ? v : [v isKindOfClass:NSNumber.class] ? [v stringValue] : @"";
}

/// `isShort`: only what tells it from others. Every property is a question of its own to the app.
- (EraSimElement *)describe:(id)handle isShort:(BOOL)isShort {
    id t = GET(id, handle, @"translation");
    ((void (*)(id, SEL, id))objc_msgSend)(t, NEED(t, @"setBridgeDelegateToken:"), _token);
    _count++;
    EraSimElement *e = [EraSimElement new];
    e.handle = handle;
    e.children = @[];
    e.role = text([handle accessibilityRole]);
    e.subrole = @"";
    e.label = text([handle accessibilityLabel]);
    e.frame = [handle accessibilityFrame];
    e.identifier = text([handle accessibilityIdentifier]);
    e.value = @"";
    e.placeholder = @"";
    e.point = CGPointMake(CGRectGetMidX(e.frame), CGRectGetMidY(e.frame));
    e.isEnabled = YES;
    if (isShort) return e;
    e.subrole = text([handle accessibilitySubrole]);
    BOOL isGroup = [e.role isEqual:NSAccessibilityGroupRole] || [e.role isEqual:NSAccessibilityScrollAreaRole], isField = [e.role isEqual:NSAccessibilityTextFieldRole] || [e.role isEqual:NSAccessibilityTextAreaRole];
    if (!isGroup) {
        e.point = [handle accessibilityActivationPoint];
        e.isEnabled = [handle isAccessibilityEnabled];
    }
    if (isField) {
        e.isFocused = [handle isAccessibilityFocused];
        e.placeholder = text([handle accessibilityPlaceholderValue]);
    }
    // What is typed into a field for a password does not leave this place, not even as dots, which tell its length.
    if (![e.subrole isEqual:NSAccessibilitySecureTextFieldSubrole]) e.value = text([handle accessibilityValue]);
    if (isGroup) for (NSString *a in [handle accessibilityActionNames]) if ([a hasPrefix:@"AXScroll"] && [a hasSuffix:@"ByPage"]) e.canScroll = YES;
    return e;
}

- (void)fill:(EraSimElement *)e depth:(NSInteger)depth {
    if (depth > 40) return;
    NSMutableArray *children = [NSMutableArray new];
    CGRect screen = CGRectMake(0, 0, _size.width, _size.height);
    for (id c in [e.handle accessibilityChildren]) {
        if (_count >= mostElements || _end.timeIntervalSinceNow <= 0) return;
        id t = GET(id, c, @"translation");
        ((void (*)(id, SEL, id))objc_msgSend)(t, NEED(t, @"setBridgeDelegateToken:"), _token);
        // A long page tells all of itself, and what is out of sight does not matter.
        CGRect frame = [c accessibilityFrame];
        if (!CGRectIsEmpty(frame) && !CGRectIntersectsRect(frame, screen)) { _count++; continue; }
        EraSimElement *child = [self describe:c isShort:NO];
        [self fill:child depth:depth + 1];
        [children addObject:child];
    }
    if (children.count == 0 && depth > 0 && [e.role isEqual:NSAccessibilityGroupRole] && ![e.identifier isEqual:@"PopoverDismissRegion"]) [self probe:e into:children];
    e.children = children;
}

/// Tab bars and the like come as an empty group. What is in them shows only when each point is asked for.
- (void)probe:(EraSimElement *)group into:(NSMutableArray *)found {
    CGRect r = CGRectIntersection(group.frame, CGRectMake(0, 0, _size.width, _size.height));
    if (CGRectIsEmpty(r) || r.size.width < 24 || r.size.height < 16) return;
    // A row at a time. Bars are one row, or two on the way to it.
    NSInteger rows = MAX(1, (NSInteger)(r.size.height / 88));
    CGFloat step = MAX(26, r.size.width * rows / mostProbes);
    for (NSInteger row = 0; row < rows; row++) {
        CGFloat y = r.origin.y + r.size.height * (row + 0.5) / rows;
        // A bar reaches under the line at the bottom of the screen, so its middle is lower than that of what is in it.
        if (rows == 1 && CGRectGetMaxY(r) >= _size.height - 1 && r.size.height > 60) y -= 10;
        for (CGFloat x = r.origin.x + step / 2; x < CGRectGetMaxX(r); x += step) {
            if (_probes++ >= mostProbes || _end.timeIntervalSinceNow <= 0) return;
            EraSimElement *e = [self elementAt:CGPointMake(x, y) isShort:NO];
            if (!e || CGRectEqualToRect(e.frame, group.frame) || !CGRectContainsRect(CGRectInset(r, -2, -2), e.frame)) continue;
            BOOL isKnown = NO;
            for (EraSimElement *o in found) if (CGRectEqualToRect(o.frame, e.frame) && [o.label isEqual:e.label]) isKnown = YES;
            if (!isKnown) [found addObject:e];
        }
    }
}

// MARK: Moving

- (BOOL)write:(NSString *)text into:(EraSimElement *)element {
    @try {
        _end = [NSDate dateWithTimeIntervalSinceNow:readPatience];
        if (![element.handle accessibilityIsAttributeSettable:NSAccessibilityValueAttribute]) return NO;
        [element.handle accessibilitySetValue:text forAttribute:NSAccessibilityValueAttribute];
        return YES;
    } @catch (NSException *x) { return NO; }
}

- (BOOL)touch:(EraSimTouch)touch at:(CGPoint)point {
    @try {
        if (touch == EraSimTouchDown) [self measure];
        CGPoint p = [self built:point];
        BOOL (^send)(void) = ^{
            CGPoint part = CGPointMake(MIN(MAX(p.x / self->_built.width, 0), 1), MIN(MAX(p.y / self->_built.height, 0), 1));
            return [self send:self->_touch(&part, NULL, [self layer], touch, CGSizeMake(1, 1), 0)];
        };
        if (send()) return YES;
        if (touch != EraSimTouchDown) return NO;
        // The system in the simulator has started anew since. The touch did not get there, so it does no harm to try again.
        [self reconnect];
        return send();
    } @catch (NSException *x) { return NO; }
}

- (BOOL)key:(uint32_t)usage isDown:(BOOL)isDown {
    @try {
        if (!_key) return NO;
        if (isDown) [self measure];
        if ([self send:_key([self layer], 7, usage, isDown ? 1 : 2)]) return YES;
        if (!isDown) return NO;
        [self reconnect];
        return [self send:_key([self layer], 7, usage, 1)];
    } @catch (NSException *x) { return NO; }
}

- (BOOL)setRealKeyboard:(BOOL)isThere {
    @try {
        NSError *error;
        return ((BOOL (*)(id, SEL, BOOL, unsigned char, NSError **))objc_msgSend)(_device, NEED(_device, @"setHardwareKeyboardEnabled:keyboardType:error:"), isThere, 0, &error);
    } @catch (NSException *x) { return NO; }
}

/// Every built-in screen takes touches and keys by its number. A wrong one brings the system in the simulator down.
- (uint32_t)layer {
    if (_number == 0) [NSException raise:@"EraSim" format:@"the screen has no number"];
    return 0x40000000 | _number;
}

/// NO: it did not get there.
- (BOOL)send:(void *)message {
    if (!message) return NO;
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    __block BOOL hasFailed = NO;
    ((void (*)(id, SEL, void *, BOOL, id, id))objc_msgSend)(_client, NSSelectorFromString(@"sendWithMessage:freeWhenDone:completionQueue:completion:"), message, YES, _answers, ^(NSError *e) {
        hasFailed = e != nil;
        dispatch_semaphore_signal(done);
    });
    // Without an answer nobody knows, and it must not be done twice.
    return dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 500 * NSEC_PER_MSEC)) != 0 || !hasFailed;
}
@end
#endif
