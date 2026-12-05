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

static NSString *buildReport(void) {
    NSArray<NSString *> *classKeys = @[@"Purchase", @"BuyParam", @"Download"];
    NSArray<NSString *> *imageKeys = @[@"Store", @"ASD", @"AppStore"];
    NSArray<NSString *> *methodKeys = @[@"buyParam", @"appExtVrs", @"externalVersion", @"extVrs"];

    NSMutableArray<NSString *> *classHits = [NSMutableArray array];
    NSMutableArray<NSString *> *methodHits = [NSMutableArray array];

    unsigned int classCount = 0;
    Class *classes = objc_copyClassList(&classCount);

    for (unsigned int i = 0; i < classCount; i++) {
        Class cls = classes[i];
        const char *rawName = class_getName(cls);
        if (!rawName) continue;
        NSString *name = [NSString stringWithUTF8String:rawName];
        if (!name) continue;

        const char *rawImage = class_getImageName(cls);
        NSString *image = rawImage ? [NSString stringWithUTF8String:rawImage] : @"";
        NSString *imageShort = image.length > 0 ? image.lastPathComponent : @"?";

        if (classHits.count < 300 && hasAny(name, classKeys) && hasAny(image, imageKeys)) {
            [classHits addObject:[NSString stringWithFormat:@"%@  (%@)", name, imageShort]];
        }

        if (methodHits.count >= 200) continue;

        for (int pass = 0; pass < 2; pass++) {
            Class target = (pass == 0) ? cls : object_getClass(cls);
            unsigned int methodCount = 0;
            Method *methods = class_copyMethodList(target, &methodCount);
            for (unsigned int m = 0; m < methodCount && methodHits.count < 200; m++) {
                NSString *selName = NSStringFromSelector(method_getName(methods[m]));
                if (hasAny(selName, methodKeys)) {
                    [methodHits addObject:[NSString stringWithFormat:@"%@[%@ %@]  (%@)",
                                           pass == 0 ? @"-" : @"+", name, selName, imageShort]];
                }
            }
            if (methods) free(methods);
        }
    }
    if (classes) free(classes);

    NSProcessInfo *info = [NSProcessInfo processInfo];
    NSMutableString *out = [NSMutableString string];
    [out appendFormat:@"== ModyProbe ==\niOS: %@\nProcess: %@\nClasses scanned: %u\n\n",
     info.operatingSystemVersionString, info.processName, classCount];

    [out appendFormat:@"== Classes (%lu) ==\n", (unsigned long)classHits.count];
    for (NSString *line in classHits) [out appendFormat:@"%@\n", line];

    [out appendFormat:@"\n== Methods (%lu) ==\n", (unsigned long)methodHits.count];
    for (NSString *line in methodHits) [out appendFormat:@"%@\n", line];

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
        NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:@"ModyProbe.txt"];
        [report writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];

        dispatch_async(dispatch_get_main_queue(), ^{
            [UIPasteboard generalPasteboard].string = report;

            UIViewController *top = topController();
            if (!top) return;
            UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"ModyProbe"
                                                                           message:@"تم نسخ تقرير الاستكشاف. الصقه في المحادثة."
                                                                    preferredStyle:UIAlertControllerStyleAlert];
            [alert addAction:[UIAlertAction actionWithTitle:@"حسناً" style:UIAlertActionStyleDefault handler:nil]];
            [top presentViewController:alert animated:YES completion:nil];
        });
    });
}
