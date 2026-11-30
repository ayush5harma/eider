// Keeps the share sheet open in apps that wrap it in a popover of their own.
//
// On an iPad an app may put UIActivityViewController inside its own view
// controller and present that one as a popover. On the Mac UIKit opens an
// NSPopover for the app's controller, and the share sheet inside it opens the
// system's picker in a second NSPopover. AppKit's
// -[NSPopover showRelativeToRect:ofView:preferredEdge:] first closes every
// other transient popover on the window, so the first popover closes, UIKit
// dismisses the app's controller, and that takes the picker down with it: the
// Share button appears to do nothing.
//
// Measured 2026-12-01 in Google Photos 8.2.1 (macOS 27.3): the app's popover
// was shown, the picker's 0.4 s later, and AppKit set the first one's close
// reason from _NSPopoverCloseAllPopoversRootedAtWindow inside the picker's
// own show call. A share sheet presented directly gets one popover and stays.
//
// A controller that is modal in presentation gets a popover AppKit does not
// close for another one (NSPopoverBehaviorApplicationDefined instead of
// Transient; both popovers then stayed up in the same test). So: when an app
// presents, as a popover, a controller that holds a share sheet, mark it
// modal for as long as the sheet is up, and dismiss it when the sheet reports
// that it finished, because the click outside that would have closed it on an
// iPad no longer does.
//
// A container with nothing in it but the share sheet shows as an empty bubble
// behind the picker (Google Photos: 346x476 behind a picker of 266x529, both
// on the same anchor, so 40 points of it showed on either side). Such a
// container is asked to be small enough to sit wholly behind the picker; one
// with content of its own beside the sheet is left at its size.
//
// Built into libipagroups.dylib, the one shim every app gets.

#import <UIKit/UIKit.h>
#import <objc/runtime.h>

static char kHeldKey;      // on the share sheet: the controller it keeps open (weak box)
static char kWrappedKey;   // on a completion block: it is one of ours

@interface IPAShareHold : NSObject
@property (nonatomic, weak) UIViewController *container;
@property (nonatomic) BOOL resized;
@property (nonatomic) CGSize size;
@end
@implementation IPAShareHold
@end

static UIActivityViewController *shareSheetIn(UIViewController *vc) {
    for (UIViewController *child in vc.childViewControllers) {
        if ([child isKindOfClass:UIActivityViewController.class]) return (UIActivityViewController *)child;
        UIActivityViewController *deeper = shareSheetIn(child);
        if (deeper) return deeper;
    }
    return nil;
}

// Whether the container shows nothing of its own: every visible view in it
// leads to the share sheet's.
static BOOL onlyHolds(UIView *root, UIView *sheetView) {
    if (root == sheetView) return YES;
    if (![sheetView isDescendantOfView:root]) return root.hidden || root.alpha < 0.01;
    for (UIView *sub in root.subviews) if (!onlyHolds(sub, sheetView)) return NO;
    return YES;
}

// The sheet is done: give the container back its ordinary behaviour, and
// close it unless the app already did.
static void release_hold(UIActivityViewController *sheet) {
    IPAShareHold *hold = objc_getAssociatedObject(sheet, &kHeldKey);
    if (!hold) return;
    objc_setAssociatedObject(sheet, &kHeldKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    UIViewController *container = hold.container;
    if (!container) return;
    container.modalInPresentation = NO;
    if (hold.resized) container.preferredContentSize = hold.size;
    // After the app's own handler and anything it queued have run.
    dispatch_async(dispatch_get_main_queue(), ^{
        if (container.presentingViewController && !container.isBeingDismissed)
            [container dismissViewControllerAnimated:YES completion:nil];
    });
}

static UIActivityViewControllerCompletionWithItemsHandler wrap(UIActivityViewController *sheet,
                                                               UIActivityViewControllerCompletionWithItemsHandler theirs) {
    if (theirs && objc_getAssociatedObject(theirs, &kWrappedKey)) return theirs;
    __weak UIActivityViewController *weakSheet = sheet;
    UIActivityViewControllerCompletionWithItemsHandler ours = ^(UIActivityType type, BOOL completed, NSArray *items, NSError *error) {
        if (theirs) theirs(type, completed, items, error);
        UIActivityViewController *strong = weakSheet;
        if (strong) release_hold(strong);
    };
    ours = [ours copy];
    objc_setAssociatedObject(ours, &kWrappedKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return ours;
}

static void (*real_setCompletion)(id, SEL, UIActivityViewControllerCompletionWithItemsHandler);
static void ipa_setCompletion(UIActivityViewController *self, SEL _cmd, UIActivityViewControllerCompletionWithItemsHandler handler) {
    // Whatever the app sets, before or after presenting, ours runs after it.
    real_setCompletion(self, _cmd, wrap(self, handler));
}

static void (*real_present)(id, SEL, UIViewController *, BOOL, void (^)(void));
static void ipa_present(UIViewController *self, SEL _cmd, UIViewController *presented, BOOL animated, void (^completion)(void)) {
    if (presented && presented.modalPresentationStyle == UIModalPresentationPopover
        && ![presented isKindOfClass:UIActivityViewController.class] && !presented.isModalInPresentation) {
        // The children exist once the view is loaded; presenting loads it anyway.
        [presented loadViewIfNeeded];
        UIActivityViewController *sheet = shareSheetIn(presented);
        if (sheet && !objc_getAssociatedObject(sheet, &kHeldKey)) {
            IPAShareHold *hold = [IPAShareHold new];
            hold.container = presented;
            objc_setAssociatedObject(sheet, &kHeldKey, hold, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            presented.modalInPresentation = YES;
            if (onlyHolds(presented.view, sheet.view)) {
                hold.resized = YES;
                hold.size = presented.preferredContentSize;
                // The Mac's picker measured 266x529; this stays inside it.
                presented.preferredContentSize = CGSizeMake(200, 200);
            }
            sheet.completionWithItemsHandler = sheet.completionWithItemsHandler;   // through the wrapping setter
        }
    }
    real_present(self, _cmd, presented, animated, completion);
}

__attribute__((constructor))
static void ipa_share_sheet_init(void) {
    Class sheet = objc_getClass("UIActivityViewController");
    Class controller = objc_getClass("UIViewController");
    if (!sheet || !controller) return;
    Method set = class_getInstanceMethod(sheet, @selector(setCompletionWithItemsHandler:));
    Method present = class_getInstanceMethod(controller, @selector(presentViewController:animated:completion:));
    if (!set || !present) return;
    real_setCompletion = (void *)method_setImplementation(set, (IMP)ipa_setCompletion);
    real_present = (void *)method_setImplementation(present, (IMP)ipa_present);
}
