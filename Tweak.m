#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import <objc/message.h>

static NSString *const kLock = @"ModyVersionsLock";
static const void *kAttachedKey = &kAttachedKey;

static IMP gOrigStart = NULL;
static IMP gOrigProcessOne = NULL;
static IMP gOrigProcessMany = NULL;
static BOOL gInstalled = NO;

static CFTimeInterval gArmedAt = 0;
static BOOL gPickActive = NO;

#pragma mark - Helpers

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

static void applyVersion(id purchase, NSString *versionId) {
    @try {
        SEL setter = NSSelectorFromString(@"setBuyParameters:");
        id current = sendObject(purchase, @"buyParameters");
        if (versionId.length == 0 || ![current isKindOfClass:[NSString class]] || ![purchase respondsToSelector:setter]) return;
        void (*send)(id, SEL, id) = (void (*)(id, SEL, id))objc_msgSend;
        send(purchase, setter, withVersion(current, versionId));
    } @catch (...) {}
}

static UIView *findOfferButton(UIView *view) {
    for (int depth = 0; view && depth < 6; view = view.superview, depth++) {
        if ([NSStringFromClass([view class]) isEqualToString:@"AppStore.OfferButton"]) return view;
    }
    return nil;
}

#pragma mark - Version picker

@interface ModyVersionPicker : UITableViewController
- (instancetype)initWithAdamId:(NSString *)adamId
                        onPick:(void (^)(NSString *versionId))onPick
                      onCancel:(void (^)(void))onCancel;
@end

@implementation ModyVersionPicker {
    NSString *_adamId;
    void (^_onPick)(NSString *);
    void (^_onCancel)(void);
    NSArray<NSDictionary *> *_versions;
    BOOL _finished;
    UIActivityIndicatorView *_spinner;
    UILabel *_message;
}

- (instancetype)initWithAdamId:(NSString *)adamId
                        onPick:(void (^)(NSString *versionId))onPick
                      onCancel:(void (^)(void))onCancel {
    self = [super initWithStyle:UITableViewStyleInsetGrouped];
    if (self) {
        _adamId = [adamId copy];
        _onPick = [onPick copy];
        _onCancel = [onCancel copy];
        _versions = @[];
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"الإصدارات القديمة";
    self.view.semanticContentAttribute = UISemanticContentAttributeForceRightToLeft;
    self.tableView.semanticContentAttribute = UISemanticContentAttributeForceRightToLeft;

    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"إلغاء"
                                                                              style:UIBarButtonItemStylePlain
                                                                             target:self
                                                                             action:@selector(cancelTapped)];

    _spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
    _spinner.hidesWhenStopped = YES;
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithCustomView:_spinner];

    _message = [[UILabel alloc] init];
    _message.numberOfLines = 0;
    _message.textAlignment = NSTextAlignmentCenter;
    _message.textColor = [UIColor secondaryLabelColor];
    self.tableView.backgroundView = _message;

    [self loadVersions];
}

- (void)viewDidDisappear:(BOOL)animated {
    [super viewDidDisappear:animated];
    if (_finished) return;
    if (self.isBeingDismissed || self.navigationController.isBeingDismissed || self.isMovingFromParentViewController) {
        _finished = YES;
        if (_onCancel) _onCancel();
    }
}

- (void)cancelTapped {
    [self.navigationController dismissViewControllerAnimated:YES completion:nil];
}

- (void)loadVersions {
    NSString *urlString = [NSString stringWithFormat:@"https://api.timbrd.com/apple/app-version/index.php?id=%@", _adamId];
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:urlString]];
    request.timeoutInterval = 20;

    [_spinner startAnimating];

    __weak typeof(self) weakSelf = self;
    [[[NSURLSession sharedSession] dataTaskWithRequest:request
                                     completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        NSInteger status = [response isKindOfClass:[NSHTTPURLResponse class]] ? [(NSHTTPURLResponse *)response statusCode] : 0;
        NSMutableArray<NSDictionary *> *list = [NSMutableArray array];
        NSString *failure = nil;

        if (error || !data || status != 200) {
            failure = error ? error.localizedDescription : [NSString stringWithFormat:@"HTTP %ld", (long)status];
        } else {
            id json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
            NSArray *items = nil;
            if ([json isKindOfClass:[NSArray class]]) {
                items = json;
            } else if ([json isKindOfClass:[NSDictionary class]]) {
                id inner = json[@"data"];
                if ([inner isKindOfClass:[NSArray class]]) items = inner;
            }

            for (id obj in items) {
                if (![obj isKindOfClass:[NSDictionary class]]) continue;
                id v = obj[@"bundle_version"] ?: obj[@"version"];
                id e = obj[@"external_identifier"] ?: obj[@"external_id"];
                if (!v || !e) continue;
                id c = obj[@"created_at"];
                NSString *date = [c isKindOfClass:[NSString class]] ? c : @"";
                [list addObject:@{
                    @"version": [NSString stringWithFormat:@"%@", v],
                    @"evid": [NSString stringWithFormat:@"%@", e],
                    @"date": date
                }];
            }

            [list sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
                long long x = [a[@"evid"] longLongValue];
                long long y = [b[@"evid"] longLongValue];
                if (x == y) return NSOrderedSame;
                return x > y ? NSOrderedAscending : NSOrderedDescending;
            }];
        }

        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf showVersions:list failure:failure];
        });
    }] resume];
}

- (void)showVersions:(NSArray<NSDictionary *> *)list failure:(NSString *)failure {
    [_spinner stopAnimating];
    _versions = list;
    [self.tableView reloadData];

    if (failure) {
        _message.text = [NSString stringWithFormat:@"تعذر جلب قائمة الإصدارات\n%@", failure];
    } else if (list.count == 0) {
        _message.text = @"لم أجد إصدارات سابقة لهذا التطبيق";
    } else {
        _message.text = @"";
    }
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return _versions.count;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"versionCell"];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"versionCell"];
    }

    NSDictionary *item = _versions[indexPath.row];
    cell.textLabel.text = [NSString stringWithFormat:@"الإصدار %@", item[@"version"]];

    NSString *date = item[@"date"];
    if (date.length > 10) date = [date substringToIndex:10];
    cell.detailTextLabel.text = date.length > 0
        ? [NSString stringWithFormat:@"المعرّف: %@  •  %@", item[@"evid"], date]
        : [NSString stringWithFormat:@"المعرّف: %@", item[@"evid"]];
    cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    NSDictionary *item = _versions[indexPath.row];
    NSString *versionId = item[@"evid"];
    void (^pick)(NSString *) = _onPick;

    _finished = YES;
    [self.navigationController dismissViewControllerAnimated:YES completion:^{
        if (pick) pick(versionId);
    }];
}

@end

static void showPicker(NSString *adamId, void (^onPick)(NSString *), void (^onCancel)(void)) {
    UIViewController *top = topController();
    if (!top) {
        onCancel();
        return;
    }
    ModyVersionPicker *picker = [[ModyVersionPicker alloc] initWithAdamId:adamId onPick:onPick onCancel:onCancel];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:picker];
    [top presentViewController:nav animated:YES completion:nil];
}

#pragma mark - Purchase interception

static BOOL isArmed(void) {
    @synchronized (kLock) {
        return !gPickActive && gArmedAt > 0 && (CACurrentMediaTime() - gArmedAt) <= 6.0;
    }
}

static BOOL consumeArm(void) {
    @synchronized (kLock) {
        if (gPickActive || gArmedAt <= 0) return NO;
        if ((CACurrentMediaTime() - gArmedAt) > 6.0) {
            gArmedAt = 0;
            return NO;
        }
        gArmedAt = 0;
        gPickActive = YES;
        return YES;
    }
}

static void finishPick(void) {
    @synchronized (kLock) {
        gPickActive = NO;
    }
}

static BOOL tryIntercept(id selfObj, SEL cmd, id arg, id handler, IMP orig) {
    if (!isArmed() || !orig) return NO;

    id purchase = [arg isKindOfClass:[NSArray class]] ? [(NSArray *)arg firstObject] : arg;
    id params = sendObject(purchase, @"buyParameters");
    if (![params isKindOfClass:[NSString class]]) return NO;

    NSString *adamId = paramValue(params, @"salableAdamId");
    if (adamId.length == 0) return NO;
    if (!consumeArm()) return NO;

    id handlerCopy = [handler copy];
    dispatch_async(dispatch_get_main_queue(), ^{
        showPicker(adamId, ^(NSString *versionId) {
            applyVersion(purchase, versionId);
            ((void (*)(id, SEL, id, id))orig)(selfObj, cmd, arg, handlerCopy);
            finishPick();
        }, ^{
            finishPick();
        });
    });
    return YES;
}

static void hookStart(id self, SEL _cmd, id arg, id handler) {
    @try {
        if (tryIntercept(self, _cmd, arg, handler, gOrigStart)) return;
    } @catch (...) {}
    ((void (*)(id, SEL, id, id))gOrigStart)(self, _cmd, arg, handler);
}

static void hookProcessOne(id self, SEL _cmd, id arg, id handler) {
    @try {
        if (tryIntercept(self, _cmd, arg, handler, gOrigProcessOne)) return;
    } @catch (...) {}
    ((void (*)(id, SEL, id, id))gOrigProcessOne)(self, _cmd, arg, handler);
}

static void hookProcessMany(id self, SEL _cmd, id arg, id handler) {
    @try {
        if (tryIntercept(self, _cmd, arg, handler, gOrigProcessMany)) return;
    } @catch (...) {}
    ((void (*)(id, SEL, id, id))gOrigProcessMany)(self, _cmd, arg, handler);
}

static BOOL hookMethod(const char *className, NSString *selectorName, IMP replacement, IMP *original) {
    if (*original) return YES;
    Class cls = objc_getClass(className);
    if (!cls) return NO;
    Method method = class_getInstanceMethod(cls, NSSelectorFromString(selectorName));
    if (!method) return NO;
    *original = method_setImplementation(method, replacement);
    return *original != NULL;
}

static void installHook(int attempt) {
    if (gInstalled) return;

    BOOL started = hookMethod("ASDPurchaseManager", @"startPurchase:withResultHandler:", (IMP)hookStart, &gOrigStart);
    hookMethod("ASDPurchaseManager", @"processPurchase:withResponseHandler:", (IMP)hookProcessOne, &gOrigProcessOne);
    hookMethod("ASDPurchaseManager", @"processPurchases:withResponseHandler:", (IMP)hookProcessMany, &gOrigProcessMany);

    if (started) {
        gInstalled = YES;
        return;
    }

    if (attempt < 6) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
            installHook(attempt + 1);
        });
    }
}

#pragma mark - Long press on the offer button

@interface ModyLongPress : NSObject <UIGestureRecognizerDelegate>
+ (instancetype)shared;
- (void)attachToWindow:(UIWindow *)window;
@end

@implementation ModyLongPress

+ (instancetype)shared {
    static ModyLongPress *instance;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ instance = [[ModyLongPress alloc] init]; });
    return instance;
}

- (void)attachToWindow:(UIWindow *)window {
    if (!window || objc_getAssociatedObject(window, kAttachedKey)) return;

    UILongPressGestureRecognizer *press = [[UILongPressGestureRecognizer alloc] initWithTarget:self
                                                                                        action:@selector(handleLongPress:)];
    press.minimumPressDuration = 0.6;
    press.cancelsTouchesInView = YES;
    press.delegate = self;
    [window addGestureRecognizer:press];
    objc_setAssociatedObject(window, kAttachedKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer shouldReceiveTouch:(UITouch *)touch {
    return findOfferButton(touch.view) != nil;
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer
shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)otherGestureRecognizer {
    return YES;
}

- (void)handleLongPress:(UILongPressGestureRecognizer *)gesture {
    if (gesture.state != UIGestureRecognizerStateBegan) return;

    UIWindow *window = (UIWindow *)gesture.view;
    UIView *hit = [window hitTest:[gesture locationInView:window] withEvent:nil];
    UIView *button = findOfferButton(hit);
    if (![button isKindOfClass:[UIControl class]]) return;

    CFTimeInterval stamp = 0;
    @synchronized (kLock) {
        if (gPickActive) return;
        stamp = CACurrentMediaTime();
        gArmedAt = stamp;
    }

    [[[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium] impactOccurred];
    [(UIControl *)button sendActionsForControlEvents:UIControlEventTouchUpInside];

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 7 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        BOOL missed = NO;
        @synchronized (kLock) {
            if (gArmedAt == stamp) {
                gArmedAt = 0;
                missed = YES;
            }
        }
        if (missed) {
            notify(@"لم أستطع التقاط عملية التنزيل. قد يكون التطبيق مثبّتاً (زر فتح)، أو أن التنزيل يمر عبر مسار آخر.");
        }
    });
}

@end

static void attachToAllWindows(void) {
    for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            [[ModyLongPress shared] attachToWindow:window];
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
                [[ModyLongPress shared] attachToWindow:window];
            }
        }];
    });
}
