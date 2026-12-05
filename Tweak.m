#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>

static IMP gOrigStart = NULL;
static BOOL gInstalled = NO;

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

static void ModyVersionsInit(void) __attribute__((constructor));
static void ModyVersionsInit(void) {
    NSString *bundleId = [[NSBundle mainBundle] bundleIdentifier];
    if (![bundleId isEqualToString:@"com.apple.AppStore"]) return;

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 6 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        installHook(0);
    });
}
