#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>

static NSString *const kLock = @"ModyProbeLock";
static NSMutableString *gLog = nil;
static NSMutableArray<NSString *> *gDecorations = nil;
static NSUInteger gSeq = 0;
static BOOL gInstalled = NO;

static IMP gOrigStart = NULL;
static IMP gOrigProcessOne = NULL;
static IMP gOrigProcessMany = NULL;
static IMP gOrigBatch = NULL;
static IMP gOrigDecorate = NULL;

#pragma mark - Helpers

static NSString *clip(NSString *text, NSUInteger limit) {
    if (!text) return @"(nil)";
    if (text.length <= limit) return text;
    return [[text substringToIndex:limit] stringByAppendingString:@"..."];
}

static id sendObject(id target, NSString *selectorName) {
    SEL sel = NSSelectorFromString(selectorName);
    if (!target || ![target respondsToSelector:sel]) return nil;
    id (*send)(id, SEL) = (id (*)(id, SEL))objc_msgSend;
    return send(target, sel);
}

static NSString *describePurchase(id purchase) {
    if (!purchase) return @"(nil)";
    NSString *className = NSStringFromClass([purchase class]);
    id params = sendObject(purchase, @"buyParameters");
    if (params) {
        return [NSString stringWithFormat:@"%@ buyParameters=%@", className, clip([params description], 700)];
    }
    return [NSString stringWithFormat:@"%@ desc=%@", className, clip([purchase description], 300)];
}

static NSString *describeAny(id obj) {
    if (!obj) return @"(nil)";
    if ([obj isKindOfClass:[NSArray class]]) {
        NSArray *array = (NSArray *)obj;
        NSMutableArray<NSString *> *parts = [NSMutableArray array];
        for (id item in array) {
            if (parts.count >= 3) break;
            [parts addObject:describePurchase(item)];
        }
        return [NSString stringWithFormat:@"array(%lu): %@", (unsigned long)array.count,
                [parts componentsJoinedByString:@" | "]];
    }
    return describePurchase(obj);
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

#pragma mark - Reporting

static void scheduleReport(NSUInteger seq) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 4 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        NSString *report = nil;
        @synchronized (kLock) {
            if (seq != gSeq || gLog.length == 0) return;
            NSMutableString *full = [NSMutableString stringWithString:gLog];
            [full appendString:@"\n== Last decorateBuyParams ==\n"];
            for (NSString *line in gDecorations) [full appendFormat:@"%@\n", line];
            report = full;
            gLog = nil;
        }

        [UIPasteboard generalPasteboard].string = report;

        UIViewController *top = topController();
        if (!top) return;
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"ModyProbe v3"
                                                                       message:@"تم التقاط عملية شراء ونسخ التقرير. الصقه في المحادثة."
                                                                preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"حسناً" style:UIAlertActionStyleDefault handler:nil]];
        [top presentViewController:alert animated:YES completion:nil];
    });
}

static void appendLog(NSString *entry) {
    NSUInteger seq = 0;
    @synchronized (kLock) {
        if (!gLog) {
            NSProcessInfo *info = [NSProcessInfo processInfo];
            gLog = [NSMutableString stringWithFormat:@"== ModyProbe v3 ==\niOS: %@\n", info.operatingSystemVersionString];
        }
        if (gLog.length < 6000) [gLog appendFormat:@"\n%@\n", entry];
        seq = ++gSeq;
    }
    scheduleReport(seq);
}

static void rememberDecoration(NSString *entry) {
    @synchronized (kLock) {
        if (!gDecorations) gDecorations = [NSMutableArray array];
        [gDecorations addObject:entry];
        while (gDecorations.count > 2) [gDecorations removeObjectAtIndex:0];
    }
}

#pragma mark - Hooks

static void hookStart(id self, SEL _cmd, id purchase, id handler) {
    @try {
        appendLog([NSString stringWithFormat:@"[startPurchase] %@", describeAny(purchase)]);
    } @catch (...) {}
    ((void (*)(id, SEL, id, id))gOrigStart)(self, _cmd, purchase, handler);
}

static void hookProcessOne(id self, SEL _cmd, id purchase, id handler) {
    @try {
        appendLog([NSString stringWithFormat:@"[processPurchase] %@", describeAny(purchase)]);
    } @catch (...) {}
    ((void (*)(id, SEL, id, id))gOrigProcessOne)(self, _cmd, purchase, handler);
}

static void hookProcessMany(id self, SEL _cmd, id purchases, id handler) {
    @try {
        appendLog([NSString stringWithFormat:@"[processPurchases] %@", describeAny(purchases)]);
    } @catch (...) {}
    ((void (*)(id, SEL, id, id))gOrigProcessMany)(self, _cmd, purchases, handler);
}

static void hookBatch(id self, SEL _cmd, id batch, id additional, id handler) {
    @try {
        appendLog([NSString stringWithFormat:@"[purchaseBatch] batch=%@ additional=%@",
                   describeAny(batch), clip([additional description], 500)]);
    } @catch (...) {}
    ((void (*)(id, SEL, id, id, id))gOrigBatch)(self, _cmd, batch, additional, handler);
}

static id hookDecorate(id self, SEL _cmd, id offer, id activity) {
    id result = ((id (*)(id, SEL, id, id))gOrigDecorate)(self, _cmd, offer, activity);
    @try {
        rememberDecoration([NSString stringWithFormat:@"%@ -> %@",
                            NSStringFromClass([result class]), clip([result description], 700)]);
    } @catch (...) {}
    return result;
}

#pragma mark - Install

static BOOL hookMethod(const char *className, NSString *selectorName, IMP replacement, IMP *original) {
    if (*original) return YES;
    Class cls = objc_getClass(className);
    if (!cls) return NO;
    Method method = class_getInstanceMethod(cls, NSSelectorFromString(selectorName));
    if (!method) return NO;
    *original = method_setImplementation(method, replacement);
    return *original != NULL;
}

static void installHooks(int attempt) {
    if (gInstalled) return;

    BOOL ok = YES;
    ok = hookMethod("ASDPurchaseManager", @"startPurchase:withResultHandler:", (IMP)hookStart, &gOrigStart) && ok;
    ok = hookMethod("ASDPurchaseManager", @"processPurchase:withResponseHandler:", (IMP)hookProcessOne, &gOrigProcessOne) && ok;
    ok = hookMethod("ASDPurchaseManager", @"processPurchases:withResponseHandler:", (IMP)hookProcessMany, &gOrigProcessMany) && ok;
    ok = hookMethod("ASDPurchaseManager", @"purchaseBatch:additionalBuyParams:withResultHandler:", (IMP)hookBatch, &gOrigBatch) && ok;
    ok = hookMethod("ASCAppOfferStateCenter", @"decorateBuyParamsForOffer:withActivity:", (IMP)hookDecorate, &gOrigDecorate) && ok;

    if (ok) {
        gInstalled = YES;
        return;
    }

    if (attempt < 6) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
            installHooks(attempt + 1);
        });
    }
}

static void ModyProbeInit(void) __attribute__((constructor));
static void ModyProbeInit(void) {
    NSString *bundleId = [[NSBundle mainBundle] bundleIdentifier];
    if (![bundleId isEqualToString:@"com.apple.AppStore"]) return;

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 6 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        installHooks(0);
    });
}
