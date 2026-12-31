#import <Foundation/Foundation.h>
#import <IOSurface/IOSurfaceObjC.h>

NS_ASSUME_NONNULL_BEGIN

extern NSErrorDomain const EraSimErrorDomain;
typedef NS_ERROR_ENUM(EraSimErrorDomain, EraSimError) {
    /// The simulator is switched off, or there is none with this id.
    EraSimErrorNotRunning = 1,
    /// It runs, but its screen cannot be read, for example because Xcode has changed.
    EraSimErrorNoPicture = 2,
};

/// The screen of a simulator that is switched on, read directly: no window, no screen recording permission.
/// Apple does not document what this uses, so every step is checked and nothing is linked.
@interface EraSimScreen : NSObject

/// `changed` runs on `queue`, after every new picture and every rotation. A still screen says nothing. Use the object on `queue` only.
- (nullable instancetype)initWithDevice:(NSString *)udid
                        developerFolder:(NSString *)folder
                                  queue:(dispatch_queue_t)queue
                                changed:(void (^)(void))changed
                                  error:(NSError **)error;

/// The newest picture. The simulator goes on drawing into it.
@property (nonatomic, readonly, nullable) IOSurface *surface;
/// Quarter turns to the right that make the picture upright.
@property (nonatomic, readonly) NSInteger turns;
/// Switching off and on again takes several seconds, so whoever asks every second does not miss it.
@property (nonatomic, readonly) BOOL isRunning;

- (void)stop;
@end

NS_ASSUME_NONNULL_END
