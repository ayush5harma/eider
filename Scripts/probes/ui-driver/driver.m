// A test driver that runs inside an installed app: it draws the app's
// windows to PNG files, lists what is on screen, and clicks, scrolls and
// types, all from within the process. Nothing here ships in an installed app.
//
// Why in-process: a session that tests an app often has neither Screen
// Recording nor Accessibility (measured 2026-12-01: CGPreflightScreenCaptureAccess
// and AXIsProcessTrusted both false, screencapture -l refused). A library
// inside the app needs neither: UIKit draws its own windows, and an NSEvent
// handed to NSApplication is delivered like a real click.
//
// Loaded with DYLD_INSERT_LIBRARIES (see ui.sh). Commands arrive as a file,
// <container>/Library/eider-ui/cmd, one command per file; the answer is written
// to out.txt and then `done` is created.
//
//   snap NAME            every window to NAME-<n>.png
//   tree                 visible text, controls and labelled views with frames
//   tap X Y              click at a point of the first window (UIKit points)
//   hit X Y              the view under a point, its ancestors and their gestures
//   watch / touches      record the touches the windows receive, then print them
//   scroll X Y DY        move the scroll view under the point by DY points
//   type TEXT            insert TEXT at the first responder
//   key return|escape    a key press through the responder chain
//   open URL             hand the app a URL as the system would
//   fetch URL            an HTTPS request from inside the app; the result goes to fetch.txt

#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>

static NSString *gDir;

static NSArray<UIWindow *> *windows(void) {
    NSMutableArray *out = [NSMutableArray array];
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *w in ((UIWindowScene *)scene).windows) if (!w.hidden) [out addObject:w];
    }
    [out sortUsingComparator:^NSComparisonResult(UIWindow *a, UIWindow *b) {
        return a.windowLevel < b.windowLevel ? NSOrderedAscending : a.windowLevel > b.windowLevel ? NSOrderedDescending : NSOrderedSame;
    }];
    return out;
}

static NSString *snap(NSString *name) {
    NSMutableString *out = [NSMutableString string];
    NSInteger n = 0;
    for (UIWindow *w in windows()) {
        UIGraphicsImageRendererFormat *f = [UIGraphicsImageRendererFormat preferredFormat];
        f.scale = 1;
        UIGraphicsImageRenderer *r = [[UIGraphicsImageRenderer alloc] initWithSize:w.bounds.size format:f];
        __block BOOL drawn = NO;
        UIImage *image = [r imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
            drawn = [w drawViewHierarchyInRect:w.bounds afterScreenUpdates:NO];
            if (!drawn) [w.layer renderInContext:ctx.CGContext];
        }];
        NSString *path = [gDir stringByAppendingPathComponent:[NSString stringWithFormat:@"%@-%ld.png", name, (long)n++]];
        [UIImagePNGRepresentation(image) writeToFile:path atomically:YES];
        [out appendFormat:@"%@ %.0fx%.0f %@ level=%.0f drawn=%d key=%d\n", path.lastPathComponent, w.bounds.size.width, w.bounds.size.height,
            NSStringFromClass(w.class), w.windowLevel, drawn, w.isKeyWindow];
    }
    return out;
}

static NSString *textOf(UIView *v) {
    NSString *t = nil;
    if ([v isKindOfClass:UILabel.class]) t = ((UILabel *)v).text;
    else if ([v isKindOfClass:UITextField.class]) t = ((UITextField *)v).text.length ? ((UITextField *)v).text : ((UITextField *)v).placeholder;
    else if ([v isKindOfClass:UITextView.class]) t = ((UITextView *)v).text;
    else if ([v isKindOfClass:UIButton.class]) t = ((UIButton *)v).currentTitle;
    if (!t.length) t = v.accessibilityLabel;
    if (t.length > 90) t = [[t substringToIndex:90] stringByAppendingString:@"..."];
    return [t stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
}

static void walk(UIView *v, UIWindow *w, NSInteger depth, NSMutableString *out, NSInteger *count) {
    if (v.hidden || v.alpha < 0.01 || *count > 500) return;
    CGRect f = [v convertRect:v.bounds toView:w];
    if (!CGRectIntersectsRect(f, w.bounds)) return;
    NSString *t = textOf(v);
    BOOL control = [v isKindOfClass:UIControl.class] || [v isKindOfClass:UICollectionViewCell.class] || [v isKindOfClass:UITableViewCell.class];
    if (t.length || control) {
        (*count)++;
        [out appendFormat:@"%.0f,%.0f %.0fx%.0f %@%@ %@\n", CGRectGetMidX(f), CGRectGetMidY(f), f.size.width, f.size.height,
            NSStringFromClass(v.class), control ? @"*" : @"", t.length ? [NSString stringWithFormat:@"\"%@\"", t] : @""];
    }
    // An accessibility container that is not made of views (SwiftUI, drawn UI).
    if (!v.subviews.count) {
        NSArray *els = v.accessibilityElements;
        for (id el in els) {
            if ([el isKindOfClass:UIView.class]) continue;
            NSString *l = [el accessibilityLabel];
            if (!l.length) continue;
            CGRect s = [el accessibilityFrame];
            CGRect inWindow = [w convertRect:s fromCoordinateSpace:w.screen.coordinateSpace];
            (*count)++;
            [out appendFormat:@"%.0f,%.0f %.0fx%.0f element \"%@\"\n", CGRectGetMidX(inWindow), CGRectGetMidY(inWindow), s.size.width, s.size.height, l];
        }
    }
    for (UIView *s in v.subviews) walk(s, w, depth + 1, out, count);
}

static NSString *tree(void) {
    NSMutableString *out = [NSMutableString string];
    NSInteger n = 0;
    for (UIWindow *w in windows()) {
        [out appendFormat:@"window %ld %@ %.0fx%.0f\n", (long)n++, NSStringFromClass(w.class), w.bounds.size.width, w.bounds.size.height];
        NSInteger count = 0;
        walk(w, w, 0, out, &count);
        UIViewController *top = w.rootViewController;
        while (top.presentedViewController) top = top.presentedViewController;
        [out appendFormat:@"top %@\n", NSStringFromClass(top.class)];
    }
    return out;
}

// The AppKit window that shows a UIKit window: the largest visible one.
static id hostWindow(void) {
    id app = ((id (*)(id, SEL))objc_msgSend)(NSClassFromString(@"NSApplication"), sel_registerName("sharedApplication"));
    id best = nil; CGFloat area = 0;
    for (id win in ((NSArray *(*)(id, SEL))objc_msgSend)(app, sel_registerName("windows"))) {
        if (!((BOOL (*)(id, SEL))objc_msgSend)(win, sel_registerName("isVisible"))) continue;
        CGRect f = ((CGRect (*)(id, SEL))objc_msgSend)(win, sel_registerName("frame"));
        if (f.size.width * f.size.height > area) { area = f.size.width * f.size.height; best = win; }
    }
    return best;
}

static void post(NSUInteger type, CGPoint at, id win) {
    Class NSEventClass = NSClassFromString(@"NSEvent");
    SEL make = sel_registerName("mouseEventWithType:location:modifierFlags:timestamp:windowNumber:context:eventNumber:clickCount:pressure:");
    NSInteger number = ((NSInteger (*)(id, SEL))objc_msgSend)(win, sel_registerName("windowNumber"));
    id event = ((id (*)(id, SEL, NSUInteger, CGPoint, NSUInteger, NSTimeInterval, NSInteger, id, NSInteger, NSInteger, float))objc_msgSend)(
        NSEventClass, make, type, at, 0, NSProcessInfo.processInfo.systemUptime, number, nil, 0, 1, type == 1 ? 1.0f : 0.0f);
    id app = ((id (*)(id, SEL))objc_msgSend)(NSClassFromString(@"NSApplication"), sel_registerName("sharedApplication"));
    // Into the queue, not straight to sendEvent:. A press on a view that can
    // be dragged (every photo in Google Photos) starts AppKit's own loop,
    // which reads the queue for the release; a release handed to sendEvent:
    // never reaches it and the click produced no touch at all (2026-12-01).
    ((void (*)(id, SEL, id, BOOL))objc_msgSend)(app, sel_registerName("postEvent:atStart:"), event, NO);
}

static NSString *tap(CGFloat x, CGFloat y) {
    UIWindow *w = windows().firstObject;
    id win = hostWindow();
    if (!w || !win) return @"no window\n";
    id content = ((id (*)(id, SEL))objc_msgSend)(win, sel_registerName("contentView"));
    CGRect c = ((CGRect (*)(id, SEL))objc_msgSend)(content, sel_registerName("frame"));
    // UIKit points from the top left; AppKit points from the bottom left, at
    // whatever scale the scene is shown.
    CGPoint at = CGPointMake(x * c.size.width / w.bounds.size.width, c.size.height - y * c.size.height / w.bounds.size.height);
    UIView *hit = [w hitTest:CGPointMake(x, y) withEvent:nil];
    post(1, at, win);
    post(2, at, win);
    return [NSString stringWithFormat:@"tap %.0f,%.0f -> appkit %.0f,%.0f of %.0fx%.0f hit=%@ \"%@\"\n", x, y, at.x, at.y, c.size.width, c.size.height,
        NSStringFromClass(hit.class), textOf(hit) ?: @""];
}

static NSString *scroll(CGFloat x, CGFloat y, CGFloat dy) {
    UIWindow *w = windows().firstObject;
    UIView *v = [w hitTest:CGPointMake(x, y) withEvent:nil];
    while (v && !([v isKindOfClass:UIScrollView.class] && ((UIScrollView *)v).contentSize.height > v.bounds.size.height + 1)) v = v.superview;
    UIScrollView *s = (UIScrollView *)v;
    if (!s) return @"no scroll view there\n";
    CGFloat max = s.contentSize.height - s.bounds.size.height + s.adjustedContentInset.bottom;
    CGFloat to = MAX(-s.adjustedContentInset.top, MIN(max, s.contentOffset.y + dy));
    [s setContentOffset:CGPointMake(s.contentOffset.x, to) animated:NO];
    if ([s.delegate respondsToSelector:@selector(scrollViewDidEndDecelerating:)]) [s.delegate scrollViewDidEndDecelerating:s];
    return [NSString stringWithFormat:@"scroll %@ offset=%.0f of %.0f\n", NSStringFromClass(s.class), to, max];
}

// What is under a point and what would take a touch there: the hit view, its
// ancestors, and each one's gesture recognizers.
static NSString *hit(CGFloat x, CGFloat y) {
    NSMutableString *out = [NSMutableString string];
    for (UIWindow *w in windows().reverseObjectEnumerator) {
        UIView *v = [w hitTest:CGPointMake(x, y) withEvent:nil];
        [out appendFormat:@"window %@ level=%.0f\n", NSStringFromClass(w.class), w.windowLevel];
        for (; v; v = v.superview) {
            NSMutableArray *g = [NSMutableArray array];
            for (UIGestureRecognizer *r in v.gestureRecognizers) [g addObject:[NSString stringWithFormat:@"%@%@", NSStringFromClass(r.class), r.enabled ? @"" : @"(off)"]];
            [out appendFormat:@"  %@ %.0fx%.0f ui=%d %@\n", NSStringFromClass(v.class), v.bounds.size.width, v.bounds.size.height, v.userInteractionEnabled, [g componentsJoinedByString:@","]];
        }
    }
    return out;
}

// The touches a window receives, as UIKit hands them out: `watch` attaches a
// recognizer that only records, `touches` prints and clears what it saw. This
// is how a click made here is compared with what a recognizer in the app needs.
static NSMutableString *gTouches;
@interface EiderTouchRecorder : UIGestureRecognizer
@end
@implementation EiderTouchRecorder
- (void)note:(NSString *)what touches:(NSSet<UITouch *> *)touches event:(UIEvent *)event {
    for (UITouch *t in touches) {
        CGPoint p = [t locationInView:t.window];
        [gTouches appendFormat:@"%@ type=%ld phase=%ld taps=%lu at %.0f,%.0f all=%lu view=%@ buttons=%ld\n", what, (long)t.type, (long)t.phase,
            (unsigned long)t.tapCount, p.x, p.y, (unsigned long)event.allTouches.count, NSStringFromClass(t.view.class), (long)event.buttonMask];
    }
}
- (void)touchesBegan:(NSSet<UITouch *> *)t withEvent:(UIEvent *)e { [self note:@"began" touches:t event:e]; }
- (void)touchesMoved:(NSSet<UITouch *> *)t withEvent:(UIEvent *)e { [self note:@"moved" touches:t event:e]; }
- (void)touchesEnded:(NSSet<UITouch *> *)t withEvent:(UIEvent *)e { [self note:@"ended" touches:t event:e]; self.state = UIGestureRecognizerStateFailed; }
- (void)touchesCancelled:(NSSet<UITouch *> *)t withEvent:(UIEvent *)e { [self note:@"cancelled" touches:t event:e]; self.state = UIGestureRecognizerStateFailed; }
- (BOOL)canPreventGestureRecognizer:(UIGestureRecognizer *)g { return NO; }
- (BOOL)canBePreventedByGestureRecognizer:(UIGestureRecognizer *)g { return NO; }
@end

// Every UIEvent the application dispatches and every NSEvent AppKit does,
// while watching: where a click stops between AppKit and UIKit.
static void (*gOrigSend)(id, SEL, UIEvent *);
static void recordSend(id self, SEL _cmd, UIEvent *e) {
    if (gTouches && e.type != UIEventTypeHover) [gTouches appendFormat:@"uievent type=%ld subtype=%ld touches=%lu\n", (long)e.type, (long)e.subtype, (unsigned long)e.allTouches.count];
    gOrigSend(self, _cmd, e);
}
static void (*gOrigNSSend)(id, SEL, id);
static void recordNSSend(id self, SEL _cmd, id e) {
    NSUInteger type = ((NSUInteger (*)(id, SEL))objc_msgSend)(e, sel_registerName("type"));
    if (gTouches && (type == 1 || type == 2 || type == 6)) {
        id win = ((id (*)(id, SEL))objc_msgSend)(e, sel_registerName("window"));
        CGPoint at = ((CGPoint (*)(id, SEL))objc_msgSend)(e, sel_registerName("locationInWindow"));
        id content = win ? ((id (*)(id, SEL))objc_msgSend)(win, sel_registerName("contentView")) : nil;
        id view = content ? ((id (*)(id, SEL, CGPoint))objc_msgSend)(content, sel_registerName("hitTest:"), at) : nil;
        NSMutableArray *chain = [NSMutableArray array];
        for (id v = view; v && chain.count < 8; v = ((id (*)(id, SEL))objc_msgSend)(v, sel_registerName("superview"))) [chain addObject:NSStringFromClass([v class])];
        [gTouches appendFormat:@"nsevent type=%lu at %.0f,%.0f window=%@ view=%@\n", (unsigned long)type, at.x, at.y, NSStringFromClass([win class]), [chain componentsJoinedByString:@"<"]];
    }
    gOrigNSSend(self, _cmd, e);
}
static void hookSends(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        Method m = class_getInstanceMethod(UIApplication.class, @selector(sendEvent:));
        gOrigSend = (void *)method_setImplementation(m, (IMP)recordSend);
        Method n = class_getInstanceMethod(NSClassFromString(@"NSApplication"), sel_registerName("sendEvent:"));
        if (n) gOrigNSSend = (void *)method_setImplementation(n, (IMP)recordNSSend);
    });
}

static UIResponder *firstResponder(UIView *v) {
    if (v.isFirstResponder) return v;
    for (UIView *s in v.subviews) { UIResponder *r = firstResponder(s); if (r) return r; }
    return nil;
}

static NSString *run(NSString *line) {
    NSArray<NSString *> *p = [line componentsSeparatedByString:@" "];
    NSString *cmd = p.firstObject;
    NSString *rest = p.count > 1 ? [[p subarrayWithRange:NSMakeRange(1, p.count - 1)] componentsJoinedByString:@" "] : @"";
    if ([cmd isEqual:@"snap"]) return snap(rest.length ? rest : @"snap");
    if ([cmd isEqual:@"tree"]) return tree();
    if ([cmd isEqual:@"tap"] && p.count >= 3) return tap(p[1].doubleValue, p[2].doubleValue);
    if ([cmd isEqual:@"watch"]) {
        gTouches = [NSMutableString string];
        hookSends();
        for (UIWindow *w in windows()) {
            EiderTouchRecorder *r = [EiderTouchRecorder new];
            r.cancelsTouchesInView = NO; r.delaysTouchesBegan = NO; r.delaysTouchesEnded = NO;
            [w addGestureRecognizer:r];
        }
        return @"recording touches\n";
    }
    if ([cmd isEqual:@"touches"]) { NSString *o = [gTouches copy] ?: @"not watching\n"; gTouches = gTouches ? [NSMutableString string] : nil; return o.length ? o : @"none\n"; }
    if ([cmd isEqual:@"active"]) {
        id app = ((id (*)(id, SEL))objc_msgSend)(NSClassFromString(@"NSApplication"), sel_registerName("sharedApplication"));
        if ([rest isEqual:@"yes"]) ((void (*)(id, SEL, BOOL))objc_msgSend)(app, sel_registerName("activateIgnoringOtherApps:"), YES);
        id win = hostWindow();
        return [NSString stringWithFormat:@"active=%d key=%d main=%d uistate=%ld\n", ((BOOL (*)(id, SEL))objc_msgSend)(app, sel_registerName("isActive")),
            ((BOOL (*)(id, SEL))objc_msgSend)(win, sel_registerName("isKeyWindow")), ((BOOL (*)(id, SEL))objc_msgSend)(win, sel_registerName("isMainWindow")),
            (long)UIApplication.sharedApplication.applicationState];
    }
    if ([cmd isEqual:@"methods"]) {
        NSMutableString *o = [NSMutableString string];
        Class c = NSClassFromString(rest);
        unsigned int n = 0; Method *ms = class_copyMethodList(c, &n);
        for (unsigned int i = 0; i < n; i++) [o appendFormat:@"%s\n", sel_getName(method_getName(ms[i]))];
        free(ms);
        return o.length ? o : @"no such class\n";
    }
    if ([cmd isEqual:@"hit"] && p.count >= 3) return hit(p[1].doubleValue, p[2].doubleValue);
    if ([cmd isEqual:@"scroll"] && p.count >= 4) return scroll(p[1].doubleValue, p[2].doubleValue, p[3].doubleValue);
    if ([cmd isEqual:@"type"]) {
        for (UIWindow *w in windows().reverseObjectEnumerator) {
            UIResponder *r = firstResponder(w);
            if ([r conformsToProtocol:@protocol(UIKeyInput)]) { [(id<UIKeyInput>)r insertText:rest]; return [NSString stringWithFormat:@"typed into %@\n", NSStringFromClass(r.class)]; }
        }
        return @"no first responder takes text\n";
    }
    if ([cmd isEqual:@"key"]) {
        for (UIWindow *w in windows().reverseObjectEnumerator) {
            UIResponder *r = firstResponder(w);
            if (!r) continue;
            if ([rest isEqual:@"return"] && [r isKindOfClass:UITextField.class]) {
                UITextField *f = (UITextField *)r;
                BOOL ok = ![f.delegate respondsToSelector:@selector(textFieldShouldReturn:)] || [f.delegate textFieldShouldReturn:f];
                [f sendActionsForControlEvents:UIControlEventEditingDidEndOnExit | UIControlEventPrimaryActionTriggered];
                return [NSString stringWithFormat:@"return -> %d\n", ok];
            }
            if ([rest isEqual:@"return"] && [r conformsToProtocol:@protocol(UIKeyInput)]) { [(id<UIKeyInput>)r insertText:@"\n"]; return @"return typed\n"; }
            if ([rest isEqual:@"escape"]) { [r resignFirstResponder]; return @"resigned\n"; }
        }
        return @"no first responder\n";
    }
    if ([cmd isEqual:@"fetch"]) {
        // A request from inside the app, answered into fetch.txt: whether the
        // app itself can reach the network (a per-app firewall, the sandbox).
        NSString *path = [gDir stringByAppendingPathComponent:@"fetch.txt"];
        [NSFileManager.defaultManager removeItemAtPath:path error:nil];
        NSURLSessionConfiguration *c = NSURLSessionConfiguration.ephemeralSessionConfiguration;
        c.timeoutIntervalForRequest = 8;
        NSDate *start = NSDate.date;
        [[[NSURLSession sessionWithConfiguration:c] dataTaskWithURL:[NSURL URLWithString:rest] completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
            NSString *o = [NSString stringWithFormat:@"status=%ld bytes=%lu error=%@ after=%.1fs\n", (long)((NSHTTPURLResponse *)r).statusCode, (unsigned long)d.length,
                e ? [NSString stringWithFormat:@"%@ %ld", e.domain, (long)e.code] : @"none", -start.timeIntervalSinceNow];
            [o writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
        }] resume];
        return @"asked; the answer lands in fetch.txt\n";
    }
    if ([cmd isEqual:@"open"]) {
        NSURL *url = [NSURL URLWithString:rest];
        if (!url) return @"not a URL\n";
        [UIApplication.sharedApplication openURL:url options:@{} completionHandler:nil];
        return @"asked the system to open it\n";
    }
    return @"unknown command\n";
}

static void poll(void) {
    NSString *cmdPath = [gDir stringByAppendingPathComponent:@"cmd"];
    NSString *line = [NSString stringWithContentsOfFile:cmdPath encoding:NSUTF8StringEncoding error:nil];
    if (line) {
        [NSFileManager.defaultManager removeItemAtPath:cmdPath error:nil];
        NSString *out;
        @try { out = run([line stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]); }
        @catch (NSException *e) { out = [NSString stringWithFormat:@"exception %@: %@\n", e.name, e.reason]; }
        [out writeToFile:[gDir stringByAppendingPathComponent:@"out.txt"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
        // A click's mouse-up lands 80 ms later: answer after the screen has caught up.
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [@"" writeToFile:[gDir stringByAppendingPathComponent:@"done"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
        });
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ poll(); });
}

__attribute__((constructor)) static void start(void) {
    // Not the temporary folder: Google Photos empties its own at launch (measured 2026-12-01).
    gDir = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/eider-ui"];
    [NSFileManager.defaultManager createDirectoryAtPath:gDir withIntermediateDirectories:YES attributes:nil error:nil];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ poll(); });
}
