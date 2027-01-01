#import <Foundation/Foundation.h>
#import <IOSurface/IOSurfaceObjC.h>

NS_ASSUME_NONNULL_BEGIN

extern NSErrorDomain const EraSimErrorDomain;
typedef NS_ERROR_ENUM(EraSimErrorDomain, EraSimError) {
    /// The simulator is switched off, or there is none with this id.
    EraSimErrorNotRunning = 1,
    /// It runs, but its screen cannot be read, for example because Xcode has changed.
    EraSimErrorNoPicture = 2,
    /// It can be looked at, but neither read nor touched.
    EraSimErrorNoHands = 3,
};

/// Which of several built-in displays is the one in use, by what they show. `before`: the one until now, or 0.
/// A folding device says of both that they are on, however it is folded. The one that is away is black all over.
NSInteger EraSimLitSurface(NSArray<IOSurface *> *surfaces, NSInteger before);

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

/// Something that a screen reader finds, as it was when it was read.
@interface EraSimElement : NSObject
/// In the words of macOS: AXButton, AXGroup and so on.
@property (nonatomic, readonly) NSString *role;
@property (nonatomic, readonly) NSString *subrole;
@property (nonatomic, readonly) NSString *label;
/// Empty for a password.
@property (nonatomic, readonly) NSString *value;
@property (nonatomic, readonly) NSString *placeholder;
@property (nonatomic, readonly) NSString *identifier;
/// In points of the upright screen, from the top left.
@property (nonatomic, readonly) CGRect frame;
/// Where the app wants it to be touched.
@property (nonatomic, readonly) CGPoint point;
@property (nonatomic, readonly) BOOL isEnabled;
@property (nonatomic, readonly) BOOL isFocused;
/// Only asked of groups.
@property (nonatomic, readonly) BOOL canScroll;
@property (nonatomic, readonly) NSArray<EraSimElement *> *children;
@end

typedef NS_ENUM(NSInteger, EraSimTouch) { EraSimTouchDown = 1, EraSimTouchUp = 2, EraSimTouchMove = 6 };

/// A finger and a screen reader for a simulator that is switched on, without any permission of macOS. As undocumented as the screen above.
/// Every call may take a while. One at a time.
@interface EraSimHands : NSObject

- (nullable instancetype)initWithDevice:(NSString *)udid developerFolder:(NSString *)folder error:(NSError **)error;

/// Of the screen that was lit when it was read last, upright, in points.
@property (nonatomic, readonly) CGSize size;
/// Looks anew which screen is lit and how it stands, without asking the app. Zero when there is none.
- (CGSize)measuredSize;
/// The process of the app that was read last.
@property (nonatomic, readonly) pid_t process;

/// The app in front, or the system when that asks something. Nil when nothing answers. An app that has not yet learned to answer has a frame of zero.
- (nullable EraSimElement *)read;
/// What a finger would hit there, without its children.
- (nullable EraSimElement *)elementAt:(CGPoint)point;
/// The same with all that is told of it, for example its text.
- (nullable EraSimElement *)wholeElementAt:(CGPoint)point;
/// Replaces the text of a field that was read last. NO: it cannot be written into.
- (BOOL)write:(NSString *)text into:(EraSimElement *)element;
/// Moves need 16 ms between them, or they are left out. NO: it did not get there.
- (BOOL)touch:(EraSimTouch)touch at:(CGPoint)point;
/// `usage`: of the keyboard page of USB. NO: it did not get there.
- (BOOL)key:(uint32_t)usage isDown:(BOOL)isDown;
/// With a real keyboard the one on the screen goes away, and what has the focus keeps it. NO: this simulator does not know that.
- (BOOL)setRealKeyboard:(BOOL)isThere;
@end

NS_ASSUME_NONNULL_END
