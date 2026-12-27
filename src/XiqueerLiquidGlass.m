// XiqueerLiquidGlass-4 — reconstructed from XiqueerLiquidGlass-3.dylib
// (70,544 bytes, arm64) and fixed for the double tab bar.
//
// What -3 did (reverse-engineered, see README):
//   1. Hooked NSBundle infoDictionary / objectForInfoDictionaryKey: so
//      UIDesignRequiresCompatibility reads as NO -> iOS 26 design on.
//   2. Hooked CYTabBar layoutSubviews -> add a UIGlassEffect capsule
//      (tag 'XQGL') behind the custom buttons.
//   3. Hooked KGOTabBar layoutSubviews -> if it is a UITabBar, hide its
//      non-system direct subviews; otherwise add the capsule.
//   4. Replaced CYTabBarConfig backgroundColor with clearColor.
//
// Why -3 shows two offset icon sets: with the iOS 26 design enabled the
// system UITabBar renders its own floating glass capsule and its own
// UITabBarButtons. The host's custom buttons are not direct subviews of
// KGOTabBar (they live in the CYTabBar container), so step 3 never hid
// them, and step 2 added a second capsule. Result: system buttons +
// custom buttons, offset from each other, two capsule outlines.
//
// Fix in -4: one source of truth per hierarchy.
//   - If a UITabBar with items exists inside CYTabBar (or self is one),
//     the system bar is the only bar: no plugin capsule, and custom
//     button content outside the system buttons is hidden recursively.
//   - Only when there is no system bar does the plugin draw its own
//     capsule, aligned to the union frame of the custom buttons
//     instead of bounds-minus-safe-area (the old vertical offset).

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>

static const NSInteger XQGlassTag = 0x5851474C; // 'XQGL'

static id (*orig_objectForInfoDictionaryKey)(id, SEL, id);
static id (*orig_infoDictionary)(id, SEL);
static void (*orig_cyLayoutSubviews)(id, SEL);
static void (*orig_kgoLayoutSubviews)(id, SEL);

// ---------- helpers ----------

static BOOL XQClassNameHasPrefix(id obj, NSString *prefix) {
    return [NSStringFromClass([obj class]) hasPrefix:prefix];
}

static BOOL XQIsSystemTabBarView(UIView *view) {
    return XQClassNameHasPrefix(view, @"_UI") ||
           XQClassNameHasPrefix(view, @"UITabBar");
}

// First descendant (or self) UITabBar that actually has items.
static UITabBar *XQFindSystemTabBar(UIView *view) {
    if ([view isKindOfClass:[UITabBar class]]) {
        UITabBar *bar = (UITabBar *)view;
        if (bar.items.count > 0) {
            return bar;
        }
    }
    for (UIView *sub in view.subviews) {
        UITabBar *found = XQFindSystemTabBar(sub);
        if (found != nil) {
            return found;
        }
    }
    return nil;
}

static BOOL XQContainsView(UIView *view, UIView *target) {
    if (view == target) {
        return YES;
    }
    for (UIView *sub in view.subviews) {
        if (XQContainsView(sub, target)) {
            return YES;
        }
    }
    return NO;
}

static void XQHideView(UIView *view) {
    view.hidden = YES;
    view.alpha = 0;
    view.userInteractionEnabled = NO;
}

// Hide custom (non-system) content inside a system UITabBar, recursively.
// System containers (_UI*, UITabBar*) are descended into; anything inside
// a UITabBarButton is left alone.
static void XQHideCustomContentInTabBar(UIView *view, BOOL insideSystemButton) {
    for (UIView *sub in view.subviews) {
        if (sub.tag == XQGlassTag) {
            XQHideView(sub);
            continue;
        }
        if (XQIsSystemTabBarView(sub)) {
            BOOL inButton = insideSystemButton ||
                XQClassNameHasPrefix(sub, @"UITabBarButton");
            XQHideCustomContentInTabBar(sub, inButton);
            continue;
        }
        if (insideSystemButton) {
            continue;
        }
        if ([sub isKindOfClass:[UIVisualEffectView class]]) {
            continue;
        }
        XQHideView(sub);
    }
}

// Hide custom button content in a container that also holds the system
// tab bar: everything that is not the tab bar, not an ancestor of it,
// and not our capsule. Backgrounds are cleared instead of hidden when
// they span most of the container (keeps layout stable).
static void XQHideCustomContentOutsideTabBar(UIView *view, UITabBar *tabBar) {
    for (UIView *sub in view.subviews) {
        if (sub == tabBar) {
            continue;
        }
        if (XQContainsView(sub, tabBar)) {
            XQHideCustomContentOutsideTabBar(sub, tabBar);
            continue;
        }
        if (sub.tag == XQGlassTag) {
            XQHideView(sub);
            continue;
        }
        BOOL buttonLike = [sub isKindOfClass:[UIControl class]] ||
                          [sub isKindOfClass:[UILabel class]] ||
                          [sub isKindOfClass:[UIImageView class]];
        if (buttonLike) {
            XQHideView(sub);
        } else if (sub.bounds.size.width >= view.bounds.size.width * 0.8 &&
                   sub.bounds.size.height >= 40) {
            sub.backgroundColor = [UIColor clearColor];
            XQHideCustomContentOutsideTabBar(sub, tabBar);
        } else {
            XQHideView(sub);
        }
    }
}

static void XQRemoveCapsule(UIView *view) {
    UIView *capsule = [view viewWithTag:XQGlassTag];
    if (capsule != nil) {
        XQHideView(capsule);
    }
}

// ---------- plugin capsule (only when there is no system bar) ----------

static void XQApplyGlassCapsuleToView(UIView *view) {
    CGRect bounds = view.bounds;
    if (bounds.size.width <= 0 || bounds.size.height <= 0) {
        return;
    }
    view.backgroundColor = [UIColor clearColor];
    view.opaque = NO;

    CGRect buttonUnion = CGRectNull;
    for (UIView *sub in view.subviews) {
        if (sub.tag == XQGlassTag) {
            continue;
        }
        if (sub.bounds.size.height <= 1.5 &&
            sub.bounds.size.width > bounds.size.width * 0.5) {
            sub.hidden = YES; // separator line
            sub.alpha = 0;
            continue;
        }
        if ([sub isKindOfClass:[UIControl class]]) {
            buttonUnion = CGRectIsNull(buttonUnion)
                ? sub.frame
                : CGRectUnion(buttonUnion, sub.frame);
            continue;
        }
        if ([sub isKindOfClass:[UILabel class]] ||
            [sub isKindOfClass:[UIImageView class]]) {
            continue;
        }
        if (sub.bounds.size.width >= bounds.size.width * 0.8 &&
            sub.bounds.size.height >= 40) {
            sub.backgroundColor = [UIColor clearColor]; // big background
        }
    }

    Class glassClass = NSClassFromString(@"UIGlassEffect");
    if (glassClass == nil) {
        return;
    }
    UIVisualEffect *effect = nil;
    SEL styleSel = NSSelectorFromString(@"effectWithStyle:");
    if ([glassClass respondsToSelector:styleSel]) {
        effect = ((id (*)(id, SEL, NSInteger))objc_msgSend)(
            glassClass, styleSel, 0);
    } else {
        effect = [[glassClass alloc] init];
    }
    if (effect == nil) {
        return;
    }

    UIView *capsule = [view viewWithTag:XQGlassTag];
    if (![capsule isKindOfClass:[UIVisualEffectView class]]) {
        capsule = [[UIVisualEffectView alloc] initWithEffect:effect];
        capsule.tag = XQGlassTag;
        capsule.userInteractionEnabled = NO;
        capsule.clipsToBounds = YES;
        [view insertSubview:capsule atIndex:0];
    }
    capsule.hidden = NO;
    capsule.alpha = 1;

    CGRect frame;
    if (!CGRectIsNull(buttonUnion)) {
        // Align to the buttons themselves, not bounds-minus-safe-area.
        frame = CGRectInset(buttonUnion, -16, -6);
        frame.origin.x = MAX(frame.origin.x, 12);
        frame.size.width = MIN(frame.size.width,
                               bounds.size.width - frame.origin.x - 12);
    } else {
        CGFloat height = MAX(bounds.size.height - view.safeAreaInsets.bottom,
                             48) - 6;
        height = MAX(height, 44);
        frame = CGRectMake(12, 3, MAX(bounds.size.width - 24, 0), height);
    }
    capsule.frame = frame;
    capsule.layer.cornerRadius = frame.size.height * 0.5;
    capsule.layer.cornerCurve = kCACornerCurveContinuous;
}

// ---------- hooks ----------

static id xq_objectForInfoDictionaryKey(id self, SEL _cmd, id key) {
    if ([key isEqualToString:@"UIDesignRequiresCompatibility"]) {
        return (id)kCFBooleanFalse;
    }
    return orig_objectForInfoDictionaryKey(self, _cmd, key);
}

static id xq_infoDictionary(id self, SEL _cmd) {
    NSDictionary *dict = orig_infoDictionary(self, _cmd);
    if (dict[@"UIDesignRequiresCompatibility"] == nil) {
        return dict;
    }
    NSMutableDictionary *copy = [dict mutableCopy];
    copy[@"UIDesignRequiresCompatibility"] = (id)kCFBooleanFalse;
    return [copy copy];
}

static void xq_cyTabBarLayoutSubviews(id self, SEL _cmd) {
    orig_cyLayoutSubviews(self, _cmd);
    UIView *view = (UIView *)self;
    UITabBar *tabBar = XQFindSystemTabBar(view);
    if (tabBar != nil && tabBar != (UITabBar *)view) {
        // System bar present: it draws the glass capsule and buttons.
        XQRemoveCapsule(view);
        view.backgroundColor = [UIColor clearColor];
        view.opaque = NO;
        XQHideCustomContentOutsideTabBar(view, tabBar);
        XQHideCustomContentInTabBar(tabBar, NO);
    } else {
        XQApplyGlassCapsuleToView(view);
    }
}

static void xq_kgoTabBarLayoutSubviews(id self, SEL _cmd) {
    orig_kgoLayoutSubviews(self, _cmd);
    UIView *view = (UIView *)self;
    if ([view isKindOfClass:[UITabBar class]]) {
        XQRemoveCapsule(view);
        view.backgroundColor = [UIColor clearColor];
        view.opaque = NO;
        XQHideCustomContentInTabBar(view, NO);
    } else {
        UITabBar *tabBar = XQFindSystemTabBar(view);
        if (tabBar != nil) {
            XQRemoveCapsule(view);
            XQHideCustomContentOutsideTabBar(view, tabBar);
            XQHideCustomContentInTabBar(tabBar, NO);
        } else {
            XQApplyGlassCapsuleToView(view);
        }
    }
}

static void XQHookMethod(Class cls, SEL sel, IMP imp, IMP *orig) {
    if (cls == Nil) {
        return;
    }
    Method method = class_getInstanceMethod(cls, sel);
    if (method == NULL) {
        return;
    }
    *orig = method_getImplementation(method);
    class_replaceMethod(cls, sel, imp, method_getTypeEncoding(method));
}

__attribute__((constructor))
static void XiqueerLiquidGlassInit(void) {
    @autoreleasepool {
        XQHookMethod([NSBundle class],
                     @selector(objectForInfoDictionaryKey:),
                     (IMP)xq_objectForInfoDictionaryKey,
                     (IMP *)&orig_objectForInfoDictionaryKey);
        XQHookMethod([NSBundle class],
                     @selector(infoDictionary),
                     (IMP)xq_infoDictionary,
                     (IMP *)&orig_infoDictionary);

        Class cyClass = NSClassFromString(@"CYTabBar");
        XQHookMethod(cyClass, @selector(layoutSubviews),
                     (IMP)xq_cyTabBarLayoutSubviews,
                     (IMP *)&orig_cyLayoutSubviews);

        Class kgoClass = NSClassFromString(@"KGOTabBar");
        // If KGOTabBar subclasses CYTabBar it inherits the CY hook;
        // hooking both would run the logic twice per layout.
        if (kgoClass != Nil &&
            (cyClass == Nil || ![kgoClass isSubclassOfClass:cyClass])) {
            XQHookMethod(kgoClass, @selector(layoutSubviews),
                         (IMP)xq_kgoTabBarLayoutSubviews,
                         (IMP *)&orig_kgoLayoutSubviews);
        }

        Class configClass = NSClassFromString(@"CYTabBarConfig");
        if (configClass != Nil) {
            Method method = class_getInstanceMethod(
                configClass, @selector(backgroundColor));
            if (method != NULL) {
                IMP imp = imp_implementationWithBlock(^UIColor *{
                    return [UIColor clearColor];
                });
                class_replaceMethod(configClass,
                                    @selector(backgroundColor),
                                    imp,
                                    method_getTypeEncoding(method));
            }
        }
    }
}
