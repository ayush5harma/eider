// What the share-sheet shim does to the controllers an app presents, without
// a window: the shim acts before UIKit's own presenting, so the marks it
// leaves can be read on controllers that never reach the screen.
//
// One line per case; run.sh checks them.

#import <UIKit/UIKit.h>

@interface Container : UIViewController
@property (nonatomic, strong) UIActivityViewController *sheet;
@property (nonatomic) BOOL extra;
@end
@implementation Container
- (void)viewDidLoad {
    [super viewDidLoad];
    self.sheet = [[UIActivityViewController alloc] initWithActivityItems:@[@"probe"] applicationActivities:nil];
    [self addChildViewController:self.sheet];
    [self.view addSubview:self.sheet.view];
    [self.sheet didMoveToParentViewController:self];
    if (self.extra) [self.view addSubview:[[UILabel alloc] initWithFrame:CGRectMake(0, 0, 100, 20)]];
}
@end

static void turn(void) { [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.2]]; }

int main(void) {
    @autoreleasepool {
        UIViewController *root = [UIViewController new];

        // A container that only holds the sheet, presented as a popover.
        Container *wrapper = [Container new];
        wrapper.modalPresentationStyle = UIModalPresentationPopover;
        wrapper.preferredContentSize = CGSizeMake(0, 450);
        [wrapper loadViewIfNeeded];
        __block int theirs = 0;
        wrapper.sheet.completionWithItemsHandler = ^(UIActivityType t, BOOL done, NSArray *items, NSError *e) { theirs++; };
        [root presentViewController:wrapper animated:NO completion:nil];
        printf("wrapper modal=%d size=%.0fx%.0f\n", wrapper.isModalInPresentation, wrapper.preferredContentSize.width, wrapper.preferredContentSize.height);
        wrapper.sheet.completionWithItemsHandler(nil, NO, nil, nil);
        turn();
        printf("wrapper-finished theirs=%d modal=%d size=%.0fx%.0f\n", theirs, wrapper.isModalInPresentation, wrapper.preferredContentSize.width, wrapper.preferredContentSize.height);

        // The app sets its handler after presenting: ours still runs after it.
        Container *late = [Container new];
        late.modalPresentationStyle = UIModalPresentationPopover;
        [root presentViewController:late animated:NO completion:nil];
        [late loadViewIfNeeded];   // the shim already did; without it nothing has
        __block int lateTheirs = 0;
        late.sheet.completionWithItemsHandler = ^(UIActivityType t, BOOL done, NSArray *items, NSError *e) { lateTheirs++; };
        late.sheet.completionWithItemsHandler = late.sheet.completionWithItemsHandler;   // read back and set again: no double call
        printf("late modal=%d\n", late.isModalInPresentation);
        late.sheet.completionWithItemsHandler(nil, YES, nil, nil);
        turn();
        printf("late-finished theirs=%d modal=%d\n", lateTheirs, late.isModalInPresentation);

        // A container with something of its own beside the sheet keeps its size.
        Container *rich = [Container new];
        rich.extra = YES;
        rich.modalPresentationStyle = UIModalPresentationPopover;
        rich.preferredContentSize = CGSizeMake(320, 450);
        [root presentViewController:rich animated:NO completion:nil];
        [rich loadViewIfNeeded];
        printf("rich modal=%d size=%.0fx%.0f\n", rich.isModalInPresentation, rich.preferredContentSize.width, rich.preferredContentSize.height);

        // Nothing else is touched.
        UIViewController *plain = [UIViewController new];
        plain.modalPresentationStyle = UIModalPresentationPopover;
        plain.preferredContentSize = CGSizeMake(300, 300);
        [root presentViewController:plain animated:NO completion:nil];
        printf("plain-popover modal=%d size=%.0fx%.0f\n", plain.isModalInPresentation, plain.preferredContentSize.width, plain.preferredContentSize.height);

        Container *sheetStyle = [Container new];
        sheetStyle.modalPresentationStyle = UIModalPresentationFormSheet;
        [root presentViewController:sheetStyle animated:NO completion:nil];
        printf("form-sheet modal=%d\n", sheetStyle.isModalInPresentation);

        UIActivityViewController *direct = [[UIActivityViewController alloc] initWithActivityItems:@[@"probe"] applicationActivities:nil];
        __block int directTheirs = 0;
        direct.completionWithItemsHandler = ^(UIActivityType t, BOOL done, NSArray *items, NSError *e) { directTheirs++; };
        printf("direct modal=%d\n", direct.isModalInPresentation);
        direct.completionWithItemsHandler(nil, NO, nil, nil);
        printf("direct-finished theirs=%d\n", directTheirs);
    }
    return 0;
}
