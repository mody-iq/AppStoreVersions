#import <UIKit/UIKit.h>
#import <objc/runtime.h>

static BOOL gProbeDone = NO;

static BOOL hasAny(NSString *text, NSArray<NSString *> *keys) {
    for (NSString *key in keys) {
        if ([text rangeOfString:key options:NSCaseInsensitiveSearch].location != NSNotFound) {
            return YES;
        }
    }
    return NO;
}

static void dumpClass(NSString *className, NSArray<NSString *> *keys, NSMutableString *out) {
    Class cls = objc_getClass(className.UTF8String);
    if (!cls) {
        [out appendFormat:@"\n[missing] %@\n", className];
        return;
    }

    [out appendFormat:@"\n== %@ ==\n", className];
    for (int pass = 0; pass < 2; pass++) {
        Class target = (pass == 0) ? cls : object_getClass(cls);
        unsigned int count = 0;
        Method *methods = class_copyMethodList(target, &count);
        for (unsigned int i = 0; i < count; i++) {
            Method method = methods[i];
            NSString *selName = NSStringFromSelector(method_getName(method));
            if (!hasAny(selName, keys)) continue;
            const char *encoding = method_getTypeEncoding(method);
            [out appendFormat:@"%@%@  %s\n", pass == 0 ? @"-" : @"+", selName, encoding ? encoding : "?"];
        }
        if (methods) free(methods);
    }
}

static NSString *buildReport(void) {
    NSProcessInfo *info = [NSProcessInfo processInfo];
    NSMutableString *out = [NSMutableString string];
    [out appendFormat:@"== ModyProbe v2 ==\niOS: %@\nProcess: %@\n",
     info.operatingSystemVersionString, info.processName];

    dumpClass(@"ASDPurchase",
              @[@"buy", @"param", @"version", @"append", @"first", @"value"], out);
    dumpClass(@"ASDPurchaseManager",
              @[@"purchase", @"buy"], out);
    dumpClass(@"ASCAppOfferStateCenter",
              @[@"decorate", @"buy", @"param", @"perform", @"action"], out);
    dumpClass(@"ASCAppOffer",
              @[@"buy", @"param"], out);
    dumpClass(@"SSPurchase",
              @[@"buy", @"param", @"version"], out);

    return out;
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

static void ModyProbeInit(void) __attribute__((constructor));
static void ModyProbeInit(void) {
    NSString *bundleId = [[NSBundle mainBundle] bundleIdentifier];
    if (![bundleId isEqualToString:@"com.apple.AppStore"]) return;

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 12 * NSEC_PER_SEC),
                   dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        if (gProbeDone) return;
        gProbeDone = YES;

        NSString *report = buildReport();
        NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:@"ModyProbe2.txt"];
        [report writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];

        dispatch_async(dispatch_get_main_queue(), ^{
            [UIPasteboard generalPasteboard].string = report;

            UIViewController *top = topController();
            if (!top) return;
            UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"ModyProbe v2"
                                                                           message:@"تم نسخ التقرير. الصقه في المحادثة."
                                                                    preferredStyle:UIAlertControllerStyleAlert];
            [alert addAction:[UIAlertAction actionWithTitle:@"حسناً" style:UIAlertActionStyleDefault handler:nil]];
            [top presentViewController:alert animated:YES completion:nil];
        });
    });
}
