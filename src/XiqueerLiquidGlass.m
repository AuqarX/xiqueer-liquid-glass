// XiqueerLiquidGlass-9 — reconstructed from XiqueerLiquidGlass-3.dylib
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
// Fix in -5/-6: one source of truth per hierarchy.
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
#import <objc/message.h>

static const NSInteger XQGlassTag = 0x5851474C; // 'XQGL'

static id (*orig_objectForInfoDictionaryKey)(id, SEL, id);
static id (*orig_infoDictionary)(id, SEL);
static void (*orig_cyLayoutSubviews)(id, SEL);
static void (*orig_kgoLayoutSubviews)(id, SEL);
static void (*orig_cyDidMoveToWindow)(id, SEL);
static void (*orig_kgoDidMoveToWindow)(id, SEL);
static void (*orig_setSelectedIndex)(id, SEL, NSUInteger);
static void (*orig_setSelectedViewController)(id, SEL, id);
static void (*orig_viewDidLayoutSubviews)(id, SEL);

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
// v8: back to the v6 shape that kept system icons on device. System
// containers (_UI*, UITabBar*) are descended into and forced visible;
// anything inside a system tab bar button (UITabBarButton or the
// private _UITabBarButton) is forced visible and left alone. A
// non-system subview is hidden as a whole, never descended into:
// v7 descended into plain containers and hid their label/image/control
// leaves, which turned out to be the system buttons' own content and
// left an empty capsule. The selected pill is not touched separately.
static void XQHideCustomContentInTabBar(UIView *view, BOOL insideSystemButton) {
    for (UIView *sub in view.subviews) {
        if (sub.tag == XQGlassTag) {
            XQHideView(sub);
            continue;
        }
        if (insideSystemButton) {
            sub.hidden = NO;
            sub.alpha = 1;
            sub.userInteractionEnabled = YES;
            XQHideCustomContentInTabBar(sub, YES);
            continue;
        }
        if (XQIsSystemTabBarView(sub)) {
            sub.hidden = NO;
            sub.alpha = 1;
            sub.userInteractionEnabled = YES;
            BOOL inButton =
                [NSStringFromClass([sub class])
                    containsString:@"TabBarButton"];
            XQHideCustomContentInTabBar(sub, inButton);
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

// v6: on device the custom buttons survived v5, so they live outside
// both the CY/KGO container and the system tab bar subtree (a host
// overlay elsewhere in the window), or the host re-shows them after
// layout. Scan the whole window for button-like views overlapping
// the system bar's row and force-hide them; callers re-run this on
// every layout, page layout and tab switch so a host restore is
// undone again. Page content is protected: scroll-view subtrees are
// never descended into, candidates must overlap the bar row, and a
// lone candidate is only hidden when it is tab-named or a container
// holding several icon/text pieces (a floating action button or a
// page button that merely sits near the bottom survives).
static void XQCountIconText(UIView *view, NSInteger *labels,
                            NSInteger *images, NSInteger *controls) {
    for (UIView *sub in view.subviews) {
        if ([sub isKindOfClass:[UILabel class]]) {
            (*labels)++;
        } else if ([sub isKindOfClass:[UIImageView class]]) {
            (*images)++;
        } else if ([sub isKindOfClass:[UIControl class]] &&
                   !XQIsSystemTabBarView(sub)) {
            (*controls)++;
        }
        XQCountIconText(sub, labels, images, controls);
    }
}

static void XQCollectCustomButtons(UIView *view, UIWindow *window,
                                   CGRect zone, UITabBar *tabBar,
                                   NSMutableArray<UIView *> *out) {
    for (UIView *sub in view.subviews) {
        if (sub == tabBar || sub.tag == XQGlassTag) {
            continue;
        }
        if (XQContainsView(sub, tabBar)) {
            XQCollectCustomButtons(sub, window, zone, tabBar, out);
            continue;
        }
        if ([sub isKindOfClass:[UIScrollView class]]) {
            continue;
        }
        CGRect frame = [sub convertRect:sub.bounds toView:window];
        BOOL inZone = CGRectIntersectsRect(frame, zone) &&
                      frame.size.width > 0 && frame.size.width <= 220 &&
                      frame.size.height > 0 && frame.size.height <= 110;
        if (inZone && !XQIsSystemTabBarView(sub) &&
            ![sub isKindOfClass:[UIVisualEffectView class]]) {
            NSString *className = NSStringFromClass([sub class]);
            BOOL tabNamed = [className containsString:@"Tab"];
            BOOL leafLike = [sub isKindOfClass:[UIControl class]] ||
                            [sub isKindOfClass:[UILabel class]] ||
                            [sub isKindOfClass:[UIImageView class]];
            BOOL containerLike = NO;
            if (!leafLike && frame.size.width >= 30 &&
                frame.size.height >= 30) {
                NSInteger labels = 0, images = 0, controls = 0;
                XQCountIconText(sub, &labels, &images, &controls);
                containerLike = controls >= 1 ||
                                (labels >= 1 && images >= 1);
            }
            if (tabNamed || leafLike || containerLike) {
                [out addObject:sub];
                continue;
            }
        }
        XQCollectCustomButtons(sub, window, zone, tabBar, out);
    }
}

static void XQHideCustomButtonsInWindow(UIWindow *window) {
    if (window == nil) {
        return;
    }
    UITabBar *tabBar = XQFindSystemTabBar(window);
    if (tabBar == nil) {
        return; // no system bar: custom buttons are the only bar
    }
    XQHideCustomContentInTabBar(tabBar, NO);
    CGRect barFrame = [tabBar convertRect:tabBar.bounds toView:window];
    CGFloat zoneTop = barFrame.size.height > 0
        ? MAX(CGRectGetMinY(barFrame) - 36, 0)
        : window.bounds.size.height - 140;
    CGRect zone = CGRectMake(0, zoneTop, window.bounds.size.width,
                             window.bounds.size.height - zoneTop);
    NSMutableArray<UIView *> *candidates = [NSMutableArray array];
    XQCollectCustomButtons(window, window, zone, tabBar, candidates);
    for (UIView *candidate in candidates) {
        BOOL hide = candidates.count >= 2;
        if (!hide) {
            NSString *className = NSStringFromClass([candidate class]);
            NSInteger labels = 0, images = 0, controls = 0;
            XQCountIconText(candidate, &labels, &images, &controls);
            hide = [className containsString:@"Tab"] ||
                   controls >= 2 || labels + images >= 2;
        }
        if (hide) {
            XQHideView(candidate);
        }
    }
}

// Clear the host's own bottom gray strip so only the glass capsule
// floats over content: container, bottom-strip ancestors/siblings,
// and the system bar's full-width background chrome. The system
// capsule (UIVisualEffectView inside the tab bar) is left alone.
static BOOL XQIsBottomStrip(UIView *view) {
    UIWindow *window = view.window;
    if (window == nil) {
        return NO;
    }
    CGRect frame = [view convertRect:view.bounds toView:window];
    return frame.size.width >= window.bounds.size.width * 0.8 &&
           frame.size.height <= 140 &&
           CGRectGetMaxY(frame) >= window.bounds.size.height - 2;
}

static void XQClearViewBackground(UIView *view) {
    view.backgroundColor = [UIColor clearColor];
    view.opaque = NO;
    view.layer.backgroundColor = [UIColor clearColor].CGColor;
}

static void XQClearHostBackgrounds(UIView *view, UITabBar *tabBar) {
    XQClearViewBackground(view);
    // Ancestors that form the bottom strip (host container chain).
    UIView *ancestor = view.superview;
    while (ancestor != nil && ![ancestor isKindOfClass:[UIWindow class]]) {
        if (XQIsBottomStrip(ancestor) ||
            XQClassNameHasPrefix(ancestor, @"CY") ||
            XQClassNameHasPrefix(ancestor, @"KGO")) {
            XQClearViewBackground(ancestor);
            // Sibling background views in the same strip.
            for (UIView *sibling in ancestor.subviews) {
                if (sibling == view || sibling == tabBar ||
                    sibling.tag == XQGlassTag ||
                    XQContainsView(sibling, view) ||
                    (tabBar != nil && XQContainsView(sibling, tabBar))) {
                    continue;
                }
                if (XQIsBottomStrip(sibling) &&
                    ![sibling isKindOfClass:[UIControl class]]) {
                    XQClearViewBackground(sibling);
                    if (![sibling isKindOfClass:[UIVisualEffectView class]]) {
                        sibling.hidden = YES;
                        sibling.alpha = 0;
                    }
                }
            }
        }
        ancestor = ancestor.superview;
    }
    if (tabBar != nil) {
        XQClearViewBackground(tabBar);
        tabBar.barTintColor = [UIColor clearColor];
        tabBar.translucent = YES;
        tabBar.backgroundImage = [[UIImage alloc] init];
        tabBar.shadowImage = [[UIImage alloc] init];
        // Full-width bar background chrome: clear only the full-width
        // background itself. v8: inners are not hidden or restored
        // (pill/capsule live there; touching them broke both ways).
        for (UIView *sub in tabBar.subviews) {
            if (XQClassNameHasPrefix(sub, @"_UIBarBackground") ||
                XQClassNameHasPrefix(sub, @"_UITabBarBackground")) {
                XQClearViewBackground(sub);
            }
        }
    }
}

// Tab switches must never lose the bar: hosts commonly toggle
// hidden/alpha on the container or system bar during the switch and
// may not trigger another layout afterwards. v8: force the bar and
// its entire subtree (system buttons, icons, labels, glass effect)
// visible. Custom content inside the bar is re-hidden by the caller
// right after this (XQHideCustomButtonsInWindow runs last in every
// layout branch), so restoring everything here cannot resurrect it.
static void XQEnsureBarVisible(UIView *view, UITabBar *tabBar) {
    view.hidden = NO;
    view.alpha = 1;
    if (tabBar == nil) {
        return;
    }
    tabBar.hidden = NO;
    tabBar.alpha = 1;
    NSMutableArray<UIView *> *stack = [NSMutableArray arrayWithObject:tabBar];
    while (stack.count > 0) {
        UIView *current = stack.lastObject;
        [stack removeLastObject];
        for (UIView *sub in current.subviews) {
            if (sub.tag == XQGlassTag) {
                continue;
            }
            sub.hidden = NO;
            sub.alpha = 1;
            sub.userInteractionEnabled = YES;
            [stack addObject:sub];
        }
    }
}

static void XQRemoveCapsule(UIView *view) {
    UIView *capsule = [view viewWithTag:XQGlassTag];
    if (capsule != nil) {
        XQHideView(capsule);
    }
}


// ---------- v9: WeChat-style native liquid glass details ----------
//
// Reference (WeChat iOS 26 tab bar video): floating glass capsule
// close to the screen bottom (~10pt gap, ~14pt side margins), gray
// selected pill that slides/stretches between tabs, selected icon
// solid black, unselected icons black outline, page content runs
// under the capsule and shows through the glass.
//
// v8 restored the single system icon set; v9 only aligns geometry
// and selection on top of it. The hide logic is untouched. Note v7
// broke icons via its hide recursion, not via selectedItem sync;
// the sync returns here on its own, without forced layout, so the
// system's pill slide animation is not snapped.

static void XQStyleSystemTabBar(UITabBar *tabBar) {
    // Selected solid black, unselected black outline: both black,
    // distinction comes from the pill and the filled selected glyph.
    tabBar.tintColor = [UIColor blackColor];
    tabBar.unselectedItemTintColor = [UIColor blackColor];
    tabBar.itemPositioning = UITabBarItemPositioningFill;
    tabBar.itemSpacing = 0;
}

// The host container anchors to the window bottom, but the system
// bar's frame includes the home-indicator safe area, so the glass
// capsule floats ~34pt above the screen bottom. Shift the bar down
// so the capsule bottom sits ~10pt from the screen bottom, like
// WeChat. Self-correcting: computed from the current window-space
// bottom every layout, so repeated calls never accumulate.
static void XQAlignSystemTabBar(UITabBar *tabBar) {
    UIWindow *window = tabBar.window;
    if (window == nil || tabBar.superview == nil) {
        return;
    }
    CGRect frame = [tabBar convertRect:tabBar.bounds toView:window];
    CGFloat safeBottom = window.safeAreaInsets.bottom;
    CGFloat targetBottom = window.bounds.size.height +
                           MAX(safeBottom - 10, 0);
    CGFloat delta = targetBottom - CGRectGetMaxY(frame);
    if (fabs(delta) > 0.5 && fabs(delta) <= 48) {
        CGRect newFrame = tabBar.frame;
        newFrame.origin.y += delta;
        tabBar.frame = newFrame;
    }
}

static UITabBarController *XQFindTabBarController(UIViewController *vc) {
    if ([vc isKindOfClass:[UITabBarController class]]) {
        return (UITabBarController *)vc;
    }
    for (UIViewController *child in vc.childViewControllers) {
        UITabBarController *found = XQFindTabBarController(child);
        if (found != nil) {
            return found;
        }
    }
    if (vc.presentedViewController != nil) {
        return XQFindTabBarController(vc.presentedViewController);
    }
    return nil;
}

// Host tab switches do not always sync the system bar's
// selectedItem, leaving the gray pill on the old tab. Align it to
// the controller index inside an animation block so the pill
// slides to the new tab instead of jumping. No forced layout:
// layoutIfNeeded here would snap the pill mid-animation.
static void XQSyncSelectedPill(UITabBarController *controller) {
    if (controller == nil) {
        return;
    }
    UITabBar *tabBar = controller.tabBar;
    if (tabBar == nil || tabBar.items.count == 0) {
        UIWindow *window = controller.view.window;
        tabBar = window != nil ? XQFindSystemTabBar(window) : nil;
    }
    if (tabBar == nil || tabBar.items.count == 0) {
        return;
    }
    NSUInteger index = controller.selectedIndex;
    if (index >= tabBar.items.count) {
        return;
    }
    UITabBarItem *item = tabBar.items[index];
    if (tabBar.selectedItem == item) {
        return;
    }
    [UIView animateWithDuration:0.35
                          delay:0
         usingSpringWithDamping:0.85
          initialSpringVelocity:0
                        options:UIViewAnimationOptionCurveEaseInOut |
                                UIViewAnimationOptionAllowUserInteraction
                     animations:^{
                         tabBar.selectedItem = item;
                         [tabBar layoutIfNeeded];
                     }
                     completion:nil];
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

// ---------- per-page bottom normalization ----------
//
// Each tab page reserves a different bottom strip (tall gray on
// home/messages/me, short white on schedule): the child page view
// ends above the bar and whatever is behind it shows through, so
// the strip height/color changes per tab. Normalize every page the
// same way: clear/hide any full-width bottom strip anywhere in the
// window, stretch full-width content views down to the window
// bottom so page content runs under the capsule, give scroll views
// a bottom inset so their last rows can scroll clear of it, and
// anchor the bar container to the window bottom so the capsule
// sits in the same place on every tab.

static BOOL XQIsHostBarView(UIView *view) {
    NSString *className = NSStringFromClass([view class]);
    return [className isEqualToString:@"CYTabBar"] ||
           [className isEqualToString:@"KGOTabBar"];
}

static void XQClearBottomStripsInView(UIView *view, UIWindow *window) {
    for (UIView *sub in view.subviews) {
        if (sub.tag == XQGlassTag || XQIsHostBarView(sub) ||
            [sub isKindOfClass:[UITabBar class]]) {
            continue;
        }
        CGRect frame = [sub convertRect:sub.bounds toView:window];
        BOOL bottomStrip =
            frame.size.width >= window.bounds.size.width * 0.8 &&
            frame.size.height <= 180 &&
            CGRectGetMaxY(frame) >= window.bounds.size.height - 2 &&
            CGRectGetMinY(frame) > window.bounds.size.height * 0.5;
        if (bottomStrip &&
            ![sub isKindOfClass:[UIControl class]] &&
            ![sub isKindOfClass:[UILabel class]] &&
            ![sub isKindOfClass:[UIImageView class]] &&
            ![sub isKindOfClass:[UIScrollView class]]) {
            XQClearViewBackground(sub);
            if (sub.subviews.count == 0 &&
                ![sub isKindOfClass:[UIVisualEffectView class]]) {
                sub.hidden = YES;
                sub.alpha = 0;
            }
        }
        XQClearBottomStripsInView(sub, window);
    }
}

static void XQExtendContentToBottom(UIView *view, UIWindow *window,
                                    CGFloat reserve) {
    for (UIView *sub in view.subviews) {
        if (sub.tag == XQGlassTag || XQIsHostBarView(sub) ||
            [sub isKindOfClass:[UITabBar class]]) {
            continue;
        }
        CGRect frame = [sub convertRect:sub.bounds toView:window];
        CGFloat windowHeight = window.bounds.size.height;
        BOOL fullWidthContent =
            frame.size.width >= window.bounds.size.width * 0.8 &&
            frame.size.height > 200 &&
            CGRectGetMinY(frame) < windowHeight - reserve &&
            CGRectGetMaxY(frame) < windowHeight - 1 &&
            CGRectGetMaxY(frame) > windowHeight - 220;
        if (fullWidthContent) {
            CGRect newFrame = sub.frame;
            newFrame.size.height += windowHeight - CGRectGetMaxY(frame);
            sub.frame = newFrame;
            frame = [sub convertRect:sub.bounds toView:window];
        }
        if ([sub isKindOfClass:[UIScrollView class]] &&
            frame.size.width >= window.bounds.size.width * 0.8 &&
            CGRectGetMaxY(frame) >= windowHeight - 2) {
            UIScrollView *scrollView = (UIScrollView *)sub;
            UIEdgeInsets inset = scrollView.contentInset;
            if (inset.bottom < reserve) {
                inset.bottom = reserve;
                scrollView.contentInset = inset;
                UIEdgeInsets indicator = scrollView.verticalScrollIndicatorInsets;
                if (indicator.bottom < reserve) {
                    indicator.bottom = reserve;
                    scrollView.verticalScrollIndicatorInsets = indicator;
                }
            }
        }
        XQExtendContentToBottom(sub, window, reserve);
    }
}

static void XQAnchorBarToWindowBottom(UIView *view, UIWindow *window) {
    if (view.superview == nil) {
        return;
    }
    CGRect frame = [view convertRect:view.bounds toView:window];
    CGFloat delta = window.bounds.size.height - CGRectGetMaxY(frame);
    if (fabs(delta) > 0.5 && fabs(delta) <= 180) {
        CGRect newFrame = view.frame;
        newFrame.origin.y += delta;
        view.frame = newFrame;
    }
}

static void XQNormalizePageBottoms(UIWindow *window) {
    UITabBar *tabBar = XQFindSystemTabBar(window);
    CGFloat reserve = 84;
    if (tabBar != nil) {
        CGRect barFrame = [tabBar convertRect:tabBar.bounds toView:window];
        reserve = MIN(MAX(window.bounds.size.height -
                          CGRectGetMinY(barFrame) + 8, 64), 140);
    }
    XQClearViewBackground(window);
    XQClearBottomStripsInView(window, window);
    XQExtendContentToBottom(window, window, reserve);
    // Capsule in the same place on every tab: host container (and a
    // free-standing system bar) anchored to the window bottom.
    NSMutableArray<UIView *> *stack = [NSMutableArray arrayWithObject:window];
    while (stack.count > 0) {
        UIView *current = stack.lastObject;
        [stack removeLastObject];
        for (UIView *sub in current.subviews) {
            if (XQIsHostBarView(sub)) {
                XQAnchorBarToWindowBottom(sub, window);
                continue;
            }
            if (sub == tabBar &&
                ![sub.superview isKindOfClass:[UITabBar class]] &&
                !XQIsHostBarView(sub.superview)) {
                XQAnchorBarToWindowBottom(sub, window);
                continue;
            }
            [stack addObject:sub];
        }
    }
    // Custom overlay buttons anywhere in the window row: hide last,
    // after anchoring, so the zone matches the final bar position.
    XQHideCustomButtonsInWindow(window);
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
        XQClearHostBackgrounds(view, tabBar);
        XQEnsureBarVisible(view, tabBar);
        XQStyleSystemTabBar(tabBar);
        XQAlignSystemTabBar(tabBar);
        XQHideCustomButtonsInWindow(view.window);
    } else {
        XQApplyGlassCapsuleToView(view);
        XQClearHostBackgrounds(view, nil);
        XQEnsureBarVisible(view, nil);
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
        XQClearHostBackgrounds(view, (UITabBar *)view);
        XQEnsureBarVisible(view, (UITabBar *)view);
        XQStyleSystemTabBar((UITabBar *)view);
        XQAlignSystemTabBar((UITabBar *)view);
        XQHideCustomButtonsInWindow(view.window);
    } else {
        UITabBar *tabBar = XQFindSystemTabBar(view);
        if (tabBar != nil) {
            XQRemoveCapsule(view);
            XQHideCustomContentOutsideTabBar(view, tabBar);
            XQHideCustomContentInTabBar(tabBar, NO);
            XQClearHostBackgrounds(view, tabBar);
            XQEnsureBarVisible(view, tabBar);
        XQStyleSystemTabBar(tabBar);
        XQAlignSystemTabBar(tabBar);
        XQHideCustomButtonsInWindow(view.window);
        } else {
            XQApplyGlassCapsuleToView(view);
            XQClearHostBackgrounds(view, nil);
            XQEnsureBarVisible(view, nil);
        }
    }
}

// After a tab switch the host may re-parent the bar, swap in a fresh
// container, or leave it hidden without another layout pass. Scan the
// window for host containers / system bars and force a relayout,
// which re-runs the layout hooks above (capsule re-added if missing,
// visibility restored). Run once now and once after the transition.
static void XQHealBarsInView(UIView *view) {
    if ([view isKindOfClass:[UIWindow class]]) {
        XQNormalizePageBottoms((UIWindow *)view);
        UITabBarController *controller = XQFindTabBarController(
            ((UIWindow *)view).rootViewController);
        XQSyncSelectedPill(controller);
    }
    NSString *className = NSStringFromClass([view class]);
    BOOL isHostBar = [className isEqualToString:@"CYTabBar"] ||
                     [className isEqualToString:@"KGOTabBar"];
    BOOL isSystemBar = [view isKindOfClass:[UITabBar class]] &&
                       ((UITabBar *)view).items.count > 0;
    if (isHostBar || isSystemBar) {
        view.hidden = NO;
        view.alpha = 1;
        [view setNeedsLayout];
        if (!isSystemBar) {
            // Host container only: forcing the system bar's layout
            // would snap the selected pill instead of letting it
            // slide to the new tab.
            [view layoutIfNeeded];
        }
    }
    for (UIView *sub in view.subviews) {
        XQHealBarsInView(sub);
    }
}

static void XQScheduleBarHeal(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        for (UIWindow *window in [UIApplication sharedApplication].windows) {
            XQHealBarsInView(window);
        }
    });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                 (int64_t)(0.35 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        for (UIWindow *window in [UIApplication sharedApplication].windows) {
            XQHealBarsInView(window);
        }
    });
    // Hosts that restore their custom buttons late in the switch
    // (animation completion) get one more pass.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                 (int64_t)(1.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        for (UIWindow *window in [UIApplication sharedApplication].windows) {
            XQHealBarsInView(window);
        }
    });
}

static void xq_cyDidMoveToWindow(id self, SEL _cmd) {
    orig_cyDidMoveToWindow(self, _cmd);
    if (((UIView *)self).window != nil) {
        XQScheduleBarHeal();
    }
}

static void xq_kgoDidMoveToWindow(id self, SEL _cmd) {
    orig_kgoDidMoveToWindow(self, _cmd);
    if (((UIView *)self).window != nil) {
        XQScheduleBarHeal();
    }
}

static void xq_setSelectedIndex(id self, SEL _cmd, NSUInteger index) {
    orig_setSelectedIndex(self, _cmd, index);
    XQSyncSelectedPill((UITabBarController *)self);
    XQScheduleBarHeal();
}

static void xq_setSelectedViewController(id self, SEL _cmd, id controller) {
    orig_setSelectedViewController(self, _cmd, controller);
    XQSyncSelectedPill((UITabBarController *)self);
    XQScheduleBarHeal();
}

// Auto Layout may re-shorten a page view after our stretch; re-run
// normalization after each page layout. Guarded against re-entry:
// stretching triggers one more layout, which then finds nothing
// left to change.
static BOOL XQNormalizing = NO;
static void xq_viewDidLayoutSubviews(id self, SEL _cmd) {
    orig_viewDidLayoutSubviews(self, _cmd);
    if (XQNormalizing) {
        return;
    }
    UIView *view = ((UIViewController *)self).view;
    UIWindow *window = view.window;
    if (window == nil ||
        view.bounds.size.width < window.bounds.size.width * 0.8) {
        return;
    }
    XQNormalizing = YES;
    XQNormalizePageBottoms(window);
    XQNormalizing = NO;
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
        XQHookMethod(cyClass, @selector(didMoveToWindow),
                     (IMP)xq_cyDidMoveToWindow,
                     (IMP *)&orig_cyDidMoveToWindow);

        Class kgoClass = NSClassFromString(@"KGOTabBar");
        // If KGOTabBar subclasses CYTabBar it inherits the CY hook;
        // hooking both would run the logic twice per layout.
        if (kgoClass != Nil &&
            (cyClass == Nil || ![kgoClass isSubclassOfClass:cyClass])) {
            XQHookMethod(kgoClass, @selector(layoutSubviews),
                         (IMP)xq_kgoTabBarLayoutSubviews,
                         (IMP *)&orig_kgoLayoutSubviews);
            XQHookMethod(kgoClass, @selector(didMoveToWindow),
                         (IMP)xq_kgoDidMoveToWindow,
                         (IMP *)&orig_kgoDidMoveToWindow);
        }

        // Tab switches: heal after selection changes even when the
        // host does not lay the bar out again.
        XQHookMethod([UITabBarController class],
                     @selector(setSelectedIndex:),
                     (IMP)xq_setSelectedIndex,
                     (IMP *)&orig_setSelectedIndex);
        XQHookMethod([UITabBarController class],
                     @selector(setSelectedViewController:),
                     (IMP)xq_setSelectedViewController,
                     (IMP *)&orig_setSelectedViewController);
        XQHookMethod([UIViewController class],
                     @selector(viewDidLayoutSubviews),
                     (IMP)xq_viewDidLayoutSubviews,
                     (IMP *)&orig_viewDidLayoutSubviews);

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
