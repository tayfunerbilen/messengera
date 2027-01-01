#import "EraSim.h"
#import <TargetConditionals.h>
#if TARGET_OS_OSX
#import <dlfcn.h>
#import <objc/message.h>

// These methods are in no header. A missing one becomes an exception here, and whoever uses this catches it.
#define NEED(o, s) ({ if (![(o) respondsToSelector:NSSelectorFromString(s)]) [NSException raise:@"EraSim" format:@"%@ has no %@", [(o) class], s]; NSSelectorFromString(s); })
#define GET(type, o, s) ((type (*)(id, SEL))objc_msgSend)((o), NEED((o), (s)))

NS_ASSUME_NONNULL_BEGIN

/// One built-in display. Folding devices have two.
@interface EraSimDisplay : NSObject
@property (nonatomic, strong) id port;
@property (nonatomic, strong) NSUUID *callbacks;
@property (nonatomic, strong, nullable) IOSurface *surface;
@property (nonatomic) BOOL isLit;
@property (nonatomic) unsigned int orientation;
/// Quarter turns to the right that make its picture upright.
@property (nonatomic, readonly) NSInteger turns;
- (void)read:(id)properties;
@end

/// Nil when there is none with this id. These three raise when something is missing.
id _Nullable EraSimFind(NSString *udid, NSString *folder);
BOOL EraSimIsBooted(id device);
NSArray<EraSimDisplay *> *EraSimDisplays(id device);

/// The display that the user of the device looks at, by their `surface`. `before`: the one it was until now.
EraSimDisplay *_Nullable EraSimLit(NSArray<EraSimDisplay *> *displays, EraSimDisplay *_Nullable before);

NS_ASSUME_NONNULL_END
#endif
