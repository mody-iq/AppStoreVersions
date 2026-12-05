#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>

static IMP gOrigStart = NULL;
static BOOL gInstalled = NO;
static const void *kProbeKey = &kProbeKey;

#pragma mark - Helpers

static BOOL hasAny(NSString *text, NSArray<NSString *> *keys) {
    for (NSString *key in keys) {
        if ([text rangeOfString:key options:NSCaseInsensitiveSearch].location != NSNotFound) {
            return YES;
        }
    }
    return NO;
}

static id sendObject(id target, NSString *selectorName) {
    SEL sel = NSSelectorFromString(selectorName);
    if (!target || ![target respondsToSelector:sel]) return nil;
    id (*send)(id, SEL) = (id (*)(id, SEL))objc_msgSend;
    return send(target, sel);
}

static UIViewController *topController(void) {
    UIWindow *target = nil;
    for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) continue;
        if (scene.activationState != UISceneActivationStateForegroundActive) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            if (window.isKeyWindow) {
                target = window;
                break;
            }
        }
        if (target) break;
    }
    UIViewController *vc = target.rootViewController;
    while (vc.presentedViewController) vc = vc.presentedViewController;
    return vc;
}

static void notify(NSString *message) {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIViewController *top = topController();
        if (!top) return;
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"ModyVersions"
                                                                       message:message
                                                                preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"حسناً" style:UIAlertActionStyleDefault handler:nil]];
        [top presentViewController:alert animated:YES completion:nil];
    });
}

#pragma mark - Version override (from ModyVersions app)

static NSArray<NSString *> *pendingOverride(void) {
    NSString *text = [UIPasteboard generalPasteboard].string;
    if (![text isKindOfClass:[NSString class]] || ![text hasPrefix:@"modyver:"]) return nil;

    NSArray<NSString *> *parts = [[text substringFromIndex:8] componentsSeparatedByString:@":"];
    if (parts.count != 2) return nil;

    NSCharacterSet *nonDigits = [[NSCharacterSet decimalDigitCharacterSet] invertedSet];
    for (NSString *part in parts) {
        if (part.length < 5 || part.length > 14) return nil;
        if ([part rangeOfCharacterFromSet:nonDigits].location != NSNotFound) return nil;
    }
    return parts;
}

static NSString *paramValue(NSString *params, NSString *key) {
    NSString *pattern = [NSString stringWithFormat:@"(?:^|&)%@=([^&]*)", key];
    NSRegularExpression *regex = [NSRegularExpression regularExpressionWithPattern:pattern options:0 error:nil];
    NSTextCheckingResult *match = [regex firstMatchInString:params options:0 range:NSMakeRange(0, params.length)];
    if (!match || match.numberOfRanges < 2) return nil;
    return [params substringWithRange:[match rangeAtIndex:1]];
}

static NSString *withVersion(NSString *params, NSString *versionId) {
    NSRegularExpression *regex = [NSRegularExpression regularExpressionWithPattern:@"appExtVrsId=[0-9]*" options:0 error:nil];
    NSTextCheckingResult *match = [regex firstMatchInString:params options:0 range:NSMakeRange(0, params.length)];
    NSString *replacement = [@"appExtVrsId=" stringByAppendingString:versionId];
    if (match) {
        return [params stringByReplacingCharactersInRange:match.range withString:replacement];
    }
    return [params stringByAppendingFormat:@"&%@", replacement];
}

static void hookStart(id self, SEL _cmd, id purchase, id handler) {
    @try {
        NSArray<NSString *> *override = pendingOverride();
        SEL setter = NSSelectorFromString(@"setBuyParameters:");
        id params = purchase ? sendObject(purchase, @"buyParameters") : nil;

        if (override && [params isKindOfClass:[NSString class]] && [purchase respondsToSelector:setter]) {
            NSString *adamId = paramValue(params, @"salableAdamId");
            if ([adamId isEqualToString:override[0]]) {
                NSString *oldId = paramValue(params, @"appExtVrsId") ?: @"(لا يوجد)";
                NSString *updated = withVersion(params, override[1]);

                void (*send)(id, SEL, id) = (void (*)(id, SEL, id))objc_msgSend;
                send(purchase, setter, updated);

                [UIPasteboard generalPasteboard].string = @"";
                notify([NSString stringWithFormat:@"تم تغيير معرّف الإصدار\nمن: %@\nإلى: %@", oldId, override[1]]);
            }
        }
    } @catch (...) {}

    ((void (*)(id, SEL, id, id))gOrigStart)(self, _cmd, purchase, handler);
}

static void installHook(int attempt) {
    if (gInstalled) return;

    Class cls = objc_getClass("ASDPurchaseManager");
    Method method = cls ? class_getInstanceMethod(cls, NSSelectorFromString(@"startPurchase:withResultHandler:")) : NULL;
    if (method) {
        gOrigStart = method_setImplementation(method, (IMP)hookStart);
        gInstalled = (gOrigStart != NULL);
    }

    if (!gInstalled && attempt < 6) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
            installHook(attempt + 1);
        });
    }
}

#pragma mark - Long press probe (recon only)

static void dumpIvars(Class cls, NSMutableString *out) {
    unsigned int count = 0;
    Ivar *ivars = class_copyIvarList(cls, &count);
    for (unsigned int i = 0; i < count && i < 30; i++) {
        const char *name = ivar_getName(ivars[i]);
        const char *type = ivar_getTypeEncoding(ivars[i]);
        [out appendFormat:@"      ivar %s  %s\n", name ? name : "?", type ? type : "?"];
    }
    if (ivars) free(ivars);
}

static void dumpMethods(Class cls, NSArray<NSString *> *keys, NSMutableString *out) {
    unsigned int count = 0;
    Method *methods = class_copyMethodList(cls, &count);
    NSUInteger printed = 0;
    for (unsigned int i = 0; i < count && printed < 40; i++) {
        NSString *name = NSStringFromSelector(method_getName(methods[i]));
        if (!hasAny(name, keys)) continue;
        const char *encoding = method_getTypeEncoding(methods[i]);
        [out appendFormat:@"      method %@  %s\n", name, encoding ? encoding : "?"];
        printed++;
    }
    if (methods) free(methods);
}

@interface ModyProbe : NSObject <UIGestureRecognizerDelegate>
+ (instancetype)shared;
- (void)attachToWindow:(UIWindow *)window;
@end

@implementation ModyProbe

+ (instancetype)shared {
    static ModyProbe *instance;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ instance = [[ModyProbe alloc] init]; });
    return instance;
}

- (void)attachToWindow:(UIWindow *)window {
    if (!window || objc_getAssociatedObject(window, kProbeKey)) return;

    UILongPressGestureRecognizer *press = [[UILongPressGestureRecognizer alloc] initWithTarget:self
                                                                                        action:@selector(handleLongPress:)];
    press.minimumPressDuration = 0.8;
    press.cancelsTouchesInView = YES;
    press.delegate = self;
    [window addGestureRecognizer:press];
    objc_setAssociatedObject(window, kProbeKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer
shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)otherGestureRecognizer {
    return YES;
}

- (void)handleLongPress:(UILongPressGestureRecognizer *)gesture {
    if (gesture.state != UIGestureRecognizerStateBegan) return;

    UIWindow *window = (UIWindow *)gesture.view;
    CGPoint point = [gesture locationInView:window];
    UIView *hit = [window hitTest:point withEvent:nil];
    if (!hit) return;

    NSArray<NSString *> *methodKeys = @[@"offer", @"action", @"press", @"tap", @"click", @"adam", @"state"];
    NSMutableString *out = [NSMutableString stringWithString:@"== ModyProbe v4 (long press) ==\n"];

    int depth = 0;
    for (UIView *view = hit; view && depth < 10; view = view.superview, depth++) {
        Class cls = [view class];
        NSString *className = NSStringFromClass(cls);
        [out appendFormat:@"\n[%d] %@  frame=%@\n", depth, className, NSStringFromCGRect(view.frame)];

        NSMutableArray<NSString *> *chain = [NSMutableArray array];
        for (Class c = class_getSuperclass(cls); c && chain.count < 6; c = class_getSuperclass(c)) {
            [chain addObject:NSStringFromClass(c)];
        }
        [out appendFormat:@"    super: %@\n", [chain componentsJoinedByString:@" > "]];

        if ([view isKindOfClass:[UIControl class]]) {
            UIControl *control = (UIControl *)view;
            [out appendFormat:@"    control events: %lu\n", (unsigned long)control.allControlEvents];
            for (id target in control.allTargets) {
                id realTarget = [target isKindOfClass:[NSNull class]] ? nil : target;
                NSArray<NSString *> *actions = [control actionsForTarget:realTarget forControlEvent:UIControlEventTouchUpInside];
                [out appendFormat:@"    target: %@  actions: %@\n",
                 realTarget ? NSStringFromClass([realTarget class]) : @"(nil)",
                 actions ? [actions componentsJoinedByString:@","] : @"-"];
            }
        }

        for (UIGestureRecognizer *recognizer in view.gestureRecognizers) {
            [out appendFormat:@"    gesture: %@\n", NSStringFromClass([recognizer class])];
        }

        if (hasAny(className, @[@"AppStore", @"ASC", @"Offer", @"Lockup"])) {
            dumpIvars(cls, out);
            dumpMethods(cls, methodKeys, out);
        }
    }

    [out appendString:@"\n== Responder chain (view controllers) ==\n"];
    UIResponder *responder = hit;
    int steps = 0;
    while (responder && steps < 14) {
        if ([responder isKindOfClass:[UIViewController class]]) {
            [out appendFormat:@"%@\n", NSStringFromClass([responder class])];
        }
        responder = responder.nextResponder;
        steps++;
    }

    [UIPasteboard generalPasteboard].string = out;
    notify(@"تم نسخ تقرير الضغطة المطوّلة. الصقه في المحادثة.");
}

@end

static void attachToAllWindows(void) {
    for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            [[ModyProbe shared] attachToWindow:window];
        }
    }
}

#pragma mark - Init

static void ModyVersionsInit(void) __attribute__((constructor));
static void ModyVersionsInit(void) {
    NSString *bundleId = [[NSBundle mainBundle] bundleIdentifier];
    if (![bundleId isEqualToString:@"com.apple.AppStore"]) return;

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 6 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        installHook(0);
        attachToAllWindows();
        [[NSNotificationCenter defaultCenter] addObserverForName:UIWindowDidBecomeVisibleNotification
                                                          object:nil
                                                           queue:[NSOperationQueue mainQueue]
                                                      usingBlock:^(NSNotification *note) {
            UIWindow *window = note.object;
            if ([window isKindOfClass:[UIWindow class]]) {
                [[ModyProbe shared] attachToWindow:window];
            }
        }];
    });
}
