#import "WCDNativeTabBar.h"
#import "WCDTabBarSettings.h"
#import "RuntimeHook.h"
#import <UIKit/UIKit.h>
#import <objc/message.h>
#include <math.h>

// Adapted from WeChatNeo's native tab layout. Keep original page identities
// 0, 1, 2, 3 and project the visible entries onto 0, 1, 3.
static const void *WCDNativeTabStateKey = &WCDNativeTabStateKey;
static const void *WCDNativeTabLabelKey = &WCDNativeTabLabelKey;
static const void *WCDNativeTabIconCenterKey = &WCDNativeTabIconCenterKey;
static const void *WCDNativeTabContactsGeometryKey = &WCDNativeTabContactsGeometryKey;
static BOOL WCDNativeDiscoverSupported;
static NSHashTable<UIView *> *WCDNativeBars;

static IMP WCDOriginalNativeLayout;
static IMP WCDOriginalNativeLayoutItems;
static IMP WCDOriginalNativeApplyGeometry;
static IMP WCDOriginalNativeSubmit;
static IMP WCDOriginalNativeIndexAtPoint;
static IMP WCDOriginalNativePreviewIndex;
static IMP WCDOriginalNativeSelectedIndex;
static IMP WCDOriginalNativeSelectionPosition;
static IMP WCDOriginalNativeItemFrame;
static IMP WCDOriginalNativeItemCenter;
static IMP WCDOriginalNativeContentLayout;
static IMP WCDOriginalNativeSingleTap;
static IMP WCDOriginalNativeDoubleTap;
static IMP WCDOriginalNativeLongPress;

static BOOL WCDNativeContract(Class cls, SEL selector, const char *result,
                              NSArray<NSString *> *arguments) {
    Method method = cls ? class_getInstanceMethod(cls, selector) : NULL;
    NSMethodSignature *signature = method ?
        [NSMethodSignature signatureWithObjCTypes:method_getTypeEncoding(method)] : nil;
    if (!signature || signature.numberOfArguments != arguments.count + 2 ||
        strcmp(signature.methodReturnType, result) != 0) return NO;
    for (NSUInteger index = 0; index < arguments.count; index++) {
        if (strcmp([signature getArgumentTypeAtIndex:index + 2], arguments[index].UTF8String)) return NO;
    }
    return YES;
}

static id WCDNativeObject(id object, NSString *name) {
    SEL selector = NSSelectorFromString(name);
    if (!WCDNativeContract([object class], selector, @encode(id), @[])) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(object, selector);
}

static NSUInteger WCDNativeIndex(id object, NSString *name) {
    SEL selector = NSSelectorFromString(name);
    if (!WCDNativeContract([object class], selector, @encode(NSUInteger), @[])) return NSNotFound;
    return ((NSUInteger (*)(id, SEL))objc_msgSend)(object, selector);
}

static BOOL WCDNativeDragging(id bar) {
    SEL selector = NSSelectorFromString(@"dragging");
    if (!WCDNativeContract([bar class], selector, @encode(BOOL), @[])) return NO;
    return ((BOOL (*)(id, SEL))objc_msgSend)(bar, selector);
}

static BOOL WCDNativeHasClass(id object, NSString *name) {
    Class cls = NSClassFromString(name);
    return cls && [object isKindOfClass:cls];
}

static UIViewController *WCDNativeOwner(UIView *bar) {
    if (!WCDNativeHasClass(bar, @"WCLiquidGlassTabBarView")) return nil;
    for (UIResponder *cursor = bar.nextResponder; cursor; cursor = cursor.nextResponder) {
        if (WCDNativeHasClass(cursor, @"NewMainTabBarViewController")) return (UIViewController *)cursor;
    }
    return nil;
}

static NSArray<UIView *> *WCDNativeItems(UIView *bar) {
    id items = WCDNativeObject(bar, @"itemViews");
    if (![items isKindOfClass:NSArray.class] || [items count] != 4) return nil;
    for (id item in items) {
        if (!WCDNativeHasClass(item, @"WCTabBarItemView") ||
            ![(UIView *)item isDescendantOfView:bar]) return nil;
    }
    return items;
}

@interface WCDNativeTabState : NSObject
@property(nonatomic, weak) UIView *bar;
@property(nonatomic) BOOL hideTitles;
@property(nonatomic) BOOL hideDiscover;
@property(nonatomic) BOOL applying;
@property(nonatomic) BOOL returningFromDiscover;
@property(nonatomic, copy) NSArray<NSString *> *titles;
@property(nonatomic, weak) UIView *hiddenDiscoverItem;
@property(nonatomic) BOOL discoverWasHidden;
@property(nonatomic, weak) UIView *movedContactsItem;
@property(nonatomic, weak) UIView *contactsContainer;
@property(nonatomic) BOOL contactsVertical;
@property(nonatomic) BOOL writingContactsGeometry;
@property(nonatomic) CGPoint nativeContactsCenter;
@property(nonatomic) CGPoint appliedContactsCenter;
@property(nonatomic, strong) NSMapTable<UIView *, NSNumber *> *selectionAlphas;
- (void)reload;
@end

@implementation WCDNativeTabState
- (instancetype)init {
    if ((self = [super init])) {
        _selectionAlphas = [NSMapTable weakToStrongObjectsMapTable];
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(reload)
            name:WCDTabBarSettingsDidChangeNotification object:nil];
        [self reload];
    }
    return self;
}
- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
}
- (void)reload {
    self.hideTitles = WCDTabBarHideTitles();
    self.hideDiscover = WCDTabBarHideDiscover() && WCDNativeDiscoverSupported;
    NSMutableArray<NSString *> *titles = [NSMutableArray arrayWithCapacity:4];
    for (NSUInteger index = 0; index < 4; index++) {
        [titles addObject:WCDTabBarTitle(index) ?: @""];
    }
    self.titles = titles;
    [self.bar setNeedsLayout];
}
@end

static WCDNativeTabState *WCDNativeState(UIView *bar) {
    if (!WCDNativeOwner(bar) || !WCDNativeItems(bar)) return nil;
    WCDNativeTabState *state = objc_getAssociatedObject(bar, WCDNativeTabStateKey);
    if (!state) {
        state = [WCDNativeTabState new];
        state.bar = bar;
        objc_setAssociatedObject(bar, WCDNativeTabStateKey, state, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if (!WCDNativeBars) WCDNativeBars = [NSHashTable weakObjectsHashTable];
        [WCDNativeBars addObject:bar];
    }
    return state;
}

static void WCDNativeRestoreLabel(UILabel *label) {
    if (![label isKindOfClass:UILabel.class]) return;
    NSDictionary *saved = objc_getAssociatedObject(label, WCDNativeTabLabelKey);
    if (!saved) return;
    if ([label.text isEqualToString:saved[@"applied"]]) label.text = saved[@"text"];
    label.hidden = [saved[@"hidden"] boolValue];
    objc_setAssociatedObject(label, WCDNativeTabLabelKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static void WCDNativeApplyTitle(WCDNativeTabState *state, UILabel *label, NSUInteger index) {
    if (![label isKindOfClass:UILabel.class]) return;
    WCDNativeRestoreLabel(label);
    if (index >= state.titles.count) return;
    NSString *title = state.titles[index];
    if (!state.hideTitles && !title.length) return;
    NSDictionary *saved = @{@"text": label.text ?: @"", @"hidden": @(label.hidden),
                            @"applied": title.length ? title : (label.text ?: @"")};
    objc_setAssociatedObject(label, WCDNativeTabLabelKey, saved, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (title.length) label.text = title;
    if (state.hideTitles) label.hidden = YES;
}

static void WCDNativeApplyContent(UIView *bar, UIView *content, NSArray<UIImageView *> *icons) {
    WCDNativeTabState *state = WCDNativeState(bar);
    NSArray<UIView *> *items = WCDNativeItems(bar);
    if (!state || !items) return;
    NSUInteger index = NSNotFound;
    for (NSUInteger itemIndex = 0; itemIndex < items.count; itemIndex++) {
        if ([content isDescendantOfView:items[itemIndex]]) {
            index = itemIndex;
            break;
        }
    }
    if (index == NSNotFound) return;
    WCDNativeApplyTitle(state, WCDNativeObject(content, @"titleLabel"), index);
    WCDNativeApplyTitle(state, WCDNativeObject(content, @"selectedTitleLabel"), index);
    if (!state.hideTitles) return;
    CGPoint contentCenter = CGPointMake(CGRectGetMidX(content.bounds), CGRectGetMidY(content.bounds));
    for (UIImageView *icon in icons) {
        CGPoint center = icon.center;
        center.y = [content convertPoint:contentCenter toView:icon.superview].y;
        if (center.y == icon.center.y) continue;
        objc_setAssociatedObject(icon, WCDNativeTabIconCenterKey, [NSValue valueWithCGPoint:icon.center],
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        icon.center = center;
    }
}

static BOOL WCDNativeHidesDiscover(UIView *bar) {
    return WCDNativeState(bar).hideDiscover;
}

static BOOL WCDNativeControllerHidesDiscover(UIViewController *controller, NSUInteger index) {
    if (index != 2) return NO;
    UIView *bar = WCDNativeObject(controller, @"tabBarView");
    return WCDNativeOwner(bar) == controller && WCDNativeHidesDiscover(bar);
}

static CGPoint WCDNativeCenter(UIView *item, UIView *coordinateView) {
    return [item convertPoint:CGPointMake(CGRectGetMidX(item.bounds), CGRectGetMidY(item.bounds))
                      toView:coordinateView];
}

static CGPoint WCDNativeContactsCenter(WCDNativeTabState *state, CGPoint center) {
    if (state.contactsVertical) center.y = state.appliedContactsCenter.y;
    else center.x = state.appliedContactsCenter.x;
    return center;
}

static WCDNativeTabState *WCDNativeContactsGeometry(UIView *item) {
    WCDNativeTabState *state = objc_getAssociatedObject(item, WCDNativeTabContactsGeometryKey);
    if (state.writingContactsGeometry || state.movedContactsItem != item ||
        !item.superview || item.superview != state.contactsContainer) return nil;
    return state;
}

static NSUInteger WCDNativeNearestIndex(UIView *bar, CGPoint point) {
    NSArray<UIView *> *items = WCDNativeItems(bar);
    if (!items) return NSNotFound;
    CGPoint first = WCDNativeCenter(items[0], bar);
    CGPoint last = WCDNativeCenter(items[3], bar);
    BOOL vertical = fabs(last.y - first.y) > fabs(last.x - first.x);
    CGFloat firstPosition = vertical ? first.y : first.x;
    CGFloat lastPosition = vertical ? last.y : last.x;
    CGFloat middle = (firstPosition + lastPosition) * 0.5;
    CGFloat position = vertical ? point.y : point.x;
    if (fabs(position - firstPosition) <= fabs(position - middle)) return 0;
    return fabs(position - middle) <= fabs(position - lastPosition) ? 1 : 3;
}

static void WCDNativeLeaveDiscover(WCDNativeTabState *state, UIView *bar) {
    UIViewController *owner = WCDNativeOwner(bar);
    if (state.returningFromDiscover || !bar.window || WCDNativeIndex(owner, @"selectedIndex") != 2) return;
    state.returningFromDiscover = YES;
    __weak UIView *weakBar = bar;
    dispatch_async(dispatch_get_main_queue(), ^{
        state.returningFromDiscover = NO;
        UIView *currentBar = weakBar;
        UIViewController *currentOwner = WCDNativeOwner(currentBar);
        if (!currentBar.window || !WCDNativeHidesDiscover(currentBar) ||
            WCDNativeIndex(currentOwner, @"selectedIndex") != 2) return;
        SEL select = @selector(setSelectedIndex:);
        if (WCDNativeContract(currentOwner.class, select, @encode(void), @[@(@encode(NSUInteger))])) {
            ((void (*)(id, SEL, NSUInteger))objc_msgSend)(currentOwner, select, 0);
        }
    });
}

static void WCDNativeLayoutDiscover(UIView *bar) {
    WCDNativeTabState *state = WCDNativeState(bar);
    if (!state || state.applying) return;
    NSArray<UIView *> *items = WCDNativeItems(bar);
    if (!items) return;
    UIView *discover = items[2];
    UIView *contacts = items[1];
    BOOL hide = state.hideDiscover;
    UIView *previousDiscover = state.hiddenDiscoverItem;
    UIView *previousContacts = state.movedContactsItem;
    if (!hide && !previousDiscover && !previousContacts && !state.selectionAlphas.count) return;
    state.applying = YES;
    BOOL visibilityChanged = previousDiscover != (hide ? discover : nil);
    if (previousDiscover && (!hide || previousDiscover != discover)) {
        previousDiscover.hidden = state.discoverWasHidden;
        state.hiddenDiscoverItem = nil;
    }
    BOOL canMoveContacts = hide && contacts.superview != nil;
    if (previousContacts && (!canMoveContacts || previousContacts != contacts ||
                             previousContacts.superview != state.contactsContainer)) {
        objc_setAssociatedObject(previousContacts, WCDNativeTabContactsGeometryKey, nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if (previousContacts.superview == state.contactsContainer) {
            CGPoint center = previousContacts.center;
            if (state.contactsVertical) center.y = state.nativeContactsCenter.y;
            else center.x = state.nativeContactsCenter.x;
            [UIView performWithoutAnimation:^{ previousContacts.center = center; }];
        }
        state.movedContactsItem = nil;
        state.contactsContainer = nil;
    }
    if (hide) {
        if (state.hiddenDiscoverItem != discover || !discover.hidden) {
            state.discoverWasHidden = discover.hidden;
            state.hiddenDiscoverItem = discover;
        }
        discover.hidden = YES;
    }
    if (canMoveContacts) {
        CGPoint first = WCDNativeCenter(items[0], contacts.superview);
        CGPoint last = WCDNativeCenter(items[3], contacts.superview);
        if (state.movedContactsItem != contacts) {
            state.nativeContactsCenter = contacts.center;
            state.movedContactsItem = contacts;
            state.contactsContainer = contacts.superview;
            objc_setAssociatedObject(contacts, WCDNativeTabContactsGeometryKey, state,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        state.contactsVertical = fabs(last.y - first.y) > fabs(last.x - first.x);
        state.appliedContactsCenter = CGPointMake((first.x + last.x) * 0.5, (first.y + last.y) * 0.5);
        CGPoint center = WCDNativeContactsCenter(state, contacts.center);
        if (!CGPointEqualToPoint(contacts.center, center)) {
            state.writingContactsGeometry = YES;
            [UIView performWithoutAnimation:^{ contacts.center = center; }];
            state.writingContactsGeometry = NO;
        }
    }
    BOOL hideSelection = hide && WCDNativeIndex(bar, @"selectedIndex") == 2 && !WCDNativeDragging(bar);
    for (NSString *name in @[@"selectionView", @"liquidLens"]) {
        UIView *view = WCDNativeObject(bar, name);
        if (![view isKindOfClass:UIView.class]) continue;
        NSNumber *alpha = [state.selectionAlphas objectForKey:view];
        if (hideSelection) {
            if (!alpha) [state.selectionAlphas setObject:@(view.alpha) forKey:view];
            view.alpha = 0;
        } else if (alpha) {
            view.alpha = alpha.doubleValue;
            [state.selectionAlphas removeObjectForKey:view];
        }
    }
    SEL update = NSSelectorFromString(@"updateSelectionPositionAnimated:layoutChange:");
    // Update once when visibility changes. Geometry setters preserve the target
    // during native animation without repeatedly restarting that animation.
    if (visibilityChanged &&
        WCDNativeContract(bar.class, update, @encode(void), @[@(@encode(BOOL)), @(@encode(BOOL))])) {
        ((void (*)(id, SEL, BOOL, BOOL))objc_msgSend)(bar, update, NO, YES);
    }
    state.applying = NO;
    if (hide) WCDNativeLeaveDiscover(state, bar);
}

static void WCDNativeLayout(id self, SEL selector) {
    ((void (*)(id, SEL))WCDOriginalNativeLayout)(self, selector);
    WCDNativeLayoutDiscover(self);
    if (!WCDNativeState(self)) return;
    for (UIView *item in WCDNativeItems(self)) {
        UIView *content = WCDNativeObject(item, @"liquidGlassContentView");
        if ([content isKindOfClass:UIView.class]) [content setNeedsLayout];
    }
}

static void WCDNativeLayoutItems(id self, SEL selector) {
    ((void (*)(id, SEL))WCDOriginalNativeLayoutItems)(self, selector);
    WCDNativeLayoutDiscover(self);
}

static void WCDNativeApplyGeometry(id self, SEL selector, BOOL animated) {
    ((void (*)(id, SEL, BOOL))WCDOriginalNativeApplyGeometry)(self, selector, animated);
    WCDNativeLayoutDiscover(self);
}

static void WCDNativeItemFrame(id self, SEL selector, CGRect frame) {
    WCDNativeTabState *state = WCDNativeContactsGeometry(self);
    if (!state) {
        ((void (*)(id, SEL, CGRect))WCDOriginalNativeItemFrame)(self, selector, frame);
        return;
    }
    CGPoint nativeCenter = CGPointMake(CGRectGetMidX(frame), CGRectGetMidY(frame));
    CGPoint center = WCDNativeContactsCenter(state, nativeCenter);
    if (!CGPointEqualToPoint(center, nativeCenter)) state.nativeContactsCenter = nativeCenter;
    frame = CGRectOffset(frame, center.x - nativeCenter.x, center.y - nativeCenter.y);
    state.writingContactsGeometry = YES;
    ((void (*)(id, SEL, CGRect))WCDOriginalNativeItemFrame)(self, selector, frame);
    state.writingContactsGeometry = NO;
}

static void WCDNativeItemCenter(id self, SEL selector, CGPoint center) {
    WCDNativeTabState *state = WCDNativeContactsGeometry(self);
    if (state) {
        CGPoint nativeCenter = center;
        center = WCDNativeContactsCenter(state, nativeCenter);
        if (!CGPointEqualToPoint(center, nativeCenter)) state.nativeContactsCenter = nativeCenter;
    }
    ((void (*)(id, SEL, CGPoint))WCDOriginalNativeItemCenter)(self, selector, center);
}

static void WCDNativeSubmit(id self, SEL selector, NSUInteger index) {
    if (index == 2 && WCDNativeHidesDiscover(self)) return;
    ((void (*)(id, SEL, NSUInteger))WCDOriginalNativeSubmit)(self, selector, index);
}

static NSUInteger WCDNativeIndexAtPoint(id self, SEL selector, CGPoint point) {
    if (WCDNativeHidesDiscover(self)) return WCDNativeNearestIndex(self, point);
    return ((NSUInteger (*)(id, SEL, CGPoint))WCDOriginalNativeIndexAtPoint)(self, selector, point);
}

static void WCDNativePreviewIndex(id self, SEL selector, NSUInteger index) {
    if (index == 2 && WCDNativeHidesDiscover(self)) {
        SEL tracking = NSSelectorFromString(@"trackingPoint");
        if (!WCDNativeContract([self class], tracking, @encode(CGPoint), @[])) return;
        CGPoint point = ((CGPoint (*)(id, SEL))objc_msgSend)(self, tracking);
        index = WCDNativeNearestIndex(self, point);
    }
    ((void (*)(id, SEL, NSUInteger))WCDOriginalNativePreviewIndex)(self, selector, index);
}

static void WCDNativeSelectedIndex(id self, SEL selector, NSUInteger index) {
    ((void (*)(id, SEL, NSUInteger))WCDOriginalNativeSelectedIndex)(self, selector, index);
    WCDNativeTabState *state = objc_getAssociatedObject(self, WCDNativeTabStateKey);
    if (state.hideDiscover || state.hiddenDiscoverItem) [(UIView *)self setNeedsLayout];
}

static CGPoint WCDNativeSelectionPosition(id self, SEL selector) {
    CGPoint position = ((CGPoint (*)(id, SEL))WCDOriginalNativeSelectionPosition)(self, selector);
    if (!WCDNativeHidesDiscover(self) || WCDNativeDragging(self) ||
        WCDNativeIndex(self, @"selectedIndex") != 1) return position;
    NSArray<UIView *> *items = WCDNativeItems(self);
    UIView *selection = WCDNativeObject(self, @"selectionView");
    if (![selection isKindOfClass:UIView.class] || !selection.superview) return position;
    CGPoint first = WCDNativeCenter(items[0], selection.superview);
    CGPoint last = WCDNativeCenter(items[3], selection.superview);
    if (fabs(last.y - first.y) > fabs(last.x - first.x)) position.y = (first.y + last.y) * 0.5;
    else position.x = (first.x + last.x) * 0.5;
    return position;
}

static void WCDNativeSingleTap(id self, SEL selector, NSUInteger index, BOOL wasSelected) {
    if (WCDNativeControllerHidesDiscover(self, index)) return;
    ((void (*)(id, SEL, NSUInteger, BOOL))WCDOriginalNativeSingleTap)(self, selector, index, wasSelected);
}

static void WCDNativeDoubleTap(id self, SEL selector, NSUInteger index, BOOL wasSelected) {
    if (WCDNativeControllerHidesDiscover(self, index)) return;
    ((void (*)(id, SEL, NSUInteger, BOOL))WCDOriginalNativeDoubleTap)(self, selector, index, wasSelected);
}

static void WCDNativeLongPress(id self, SEL selector, NSUInteger index, BOOL wasSelected) {
    if (WCDNativeControllerHidesDiscover(self, index)) return;
    ((void (*)(id, SEL, NSUInteger, BOOL))WCDOriginalNativeLongPress)(self, selector, index, wasSelected);
}

static void WCDNativeContentLayout(id self, SEL selector) {
    WCDNativeRestoreLabel(WCDNativeObject(self, @"titleLabel"));
    WCDNativeRestoreLabel(WCDNativeObject(self, @"selectedTitleLabel"));
    UIView *content = self;
    UIView *bar = content.superview;
    while (bar && !WCDNativeHasClass(bar, @"WCLiquidGlassTabBarView")) bar = bar.superview;
    NSMutableArray<UIImageView *> *icons = [NSMutableArray arrayWithCapacity:2];
    if (bar) {
        for (NSString *name in @[@"imageView", @"selectedImageView"]) {
            UIImageView *icon = WCDNativeObject(self, name);
            if (![icon isKindOfClass:UIImageView.class] || ![icon isDescendantOfView:content]) continue;
            NSValue *nativeCenter = objc_getAssociatedObject(icon, WCDNativeTabIconCenterKey);
            if (nativeCenter) {
                icon.center = nativeCenter.CGPointValue;
                objc_setAssociatedObject(icon, WCDNativeTabIconCenterKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
            [icons addObject:icon];
        }
    }
    ((void (*)(id, SEL))WCDOriginalNativeContentLayout)(self, selector);
    if (bar) WCDNativeApplyContent(bar, content, icons);
}

static void WCDNativeInstall(Class cls, NSString *name, IMP replacement, IMP *original,
                              const char *result, NSArray<NSString *> *arguments) {
    SEL selector = NSSelectorFromString(name);
    if (!WCDNativeContract(cls, selector, result, arguments)) return;
    WCDInstallMethod(cls, selector, replacement, original, result, (unsigned)arguments.count + 2, NULL);
}

void WCDInstallNativeTabBarHooks(void) {
    BOOL wasDiscoverSupported = WCDNativeDiscoverSupported;
    Class bar = NSClassFromString(@"WCLiquidGlassTabBarView");
    Class item = NSClassFromString(@"MMMainTabBarItemView");
    Class content = NSClassFromString(@"WCLiquidGlassTabBarItemContentView");
    Class controller = NSClassFromString(@"NewMainTabBarViewController");
    NSArray<NSString *> *indexArgument = @[@(@encode(NSUInteger))];
    NSArray<NSString *> *gestureArguments = @[@(@encode(NSUInteger)), @(@encode(BOOL))];
    WCDNativeInstall(item, @"setFrame:", (IMP)WCDNativeItemFrame, &WCDOriginalNativeItemFrame,
                     @encode(void), @[@(@encode(CGRect))]);
    WCDNativeInstall(item, @"setCenter:", (IMP)WCDNativeItemCenter, &WCDOriginalNativeItemCenter,
                     @encode(void), @[@(@encode(CGPoint))]);
    WCDNativeInstall(bar, @"layoutSubviews", (IMP)WCDNativeLayout, &WCDOriginalNativeLayout, @encode(void), @[]);
    WCDNativeInstall(bar, @"layoutItemViews", (IMP)WCDNativeLayoutItems, &WCDOriginalNativeLayoutItems, @encode(void), @[]);
    WCDNativeInstall(bar, @"applyGeometryAnimated:", (IMP)WCDNativeApplyGeometry, &WCDOriginalNativeApplyGeometry,
                     @encode(void), @[@(@encode(BOOL))]);
    WCDNativeInstall(bar, @"submitIndex:", (IMP)WCDNativeSubmit, &WCDOriginalNativeSubmit, @encode(void), indexArgument);
    WCDNativeInstall(bar, @"indexAtPoint:", (IMP)WCDNativeIndexAtPoint, &WCDOriginalNativeIndexAtPoint,
                     @encode(NSUInteger), @[@(@encode(CGPoint))]);
    WCDNativeInstall(bar, @"setPreviewIndex:", (IMP)WCDNativePreviewIndex, &WCDOriginalNativePreviewIndex,
                     @encode(void), indexArgument);
    WCDNativeInstall(bar, @"setSelectedIndex:", (IMP)WCDNativeSelectedIndex, &WCDOriginalNativeSelectedIndex,
                     @encode(void), indexArgument);
    WCDNativeInstall(bar, @"selectionPosition", (IMP)WCDNativeSelectionPosition, &WCDOriginalNativeSelectionPosition,
                     @encode(CGPoint), @[]);
    WCDNativeInstall(controller, @"didSingleTapTabBarItemAtIndex:wasSelected:", (IMP)WCDNativeSingleTap,
                     &WCDOriginalNativeSingleTap, @encode(void), gestureArguments);
    WCDNativeInstall(controller, @"didDoubleTapTabBarItemAtIndex:wasSelected:", (IMP)WCDNativeDoubleTap,
                     &WCDOriginalNativeDoubleTap, @encode(void), gestureArguments);
    WCDNativeInstall(controller, @"didLongPressTabBarItemAtIndex:wasSelected:", (IMP)WCDNativeLongPress,
                     &WCDOriginalNativeLongPress, @encode(void), gestureArguments);
    WCDNativeInstall(content, @"layoutSubviews", (IMP)WCDNativeContentLayout, &WCDOriginalNativeContentLayout,
                     @encode(void), @[]);
    WCDNativeDiscoverSupported = WCDOriginalNativeLayout && WCDOriginalNativeLayoutItems &&
        WCDOriginalNativeItemFrame && WCDOriginalNativeItemCenter && WCDOriginalNativeSubmit &&
        WCDOriginalNativeIndexAtPoint && WCDOriginalNativePreviewIndex && WCDOriginalNativeSelectedIndex &&
        WCDOriginalNativeSelectionPosition && WCDOriginalNativeSingleTap && WCDOriginalNativeDoubleTap &&
        WCDOriginalNativeLongPress &&
        WCDNativeContract(bar, NSSelectorFromString(@"trackingPoint"), @encode(CGPoint), @[]) &&
        WCDNativeContract(bar, NSSelectorFromString(@"selectedIndex"), @encode(NSUInteger), @[]) &&
        WCDNativeContract(bar, NSSelectorFromString(@"updateSelectionPositionAnimated:layoutChange:"),
                          @encode(void), @[@(@encode(BOOL)), @(@encode(BOOL))]) &&
        WCDNativeContract(controller, NSSelectorFromString(@"selectedIndex"), @encode(NSUInteger), @[]) &&
        WCDNativeContract(controller, @selector(setSelectedIndex:), @encode(void), indexArgument);
    if (wasDiscoverSupported != WCDNativeDiscoverSupported) WCDRefreshNativeTabBars();
}

void WCDRefreshNativeTabBars(void) {
    for (UIView *bar in WCDNativeBars.allObjects) {
        WCDNativeTabState *state = objc_getAssociatedObject(bar, WCDNativeTabStateKey);
        [state reload];
    }
}
