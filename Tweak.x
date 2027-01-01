#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <MediaPlayer/MediaPlayer.h>
#import <objc/runtime.h>
#import <roothide.h>
#import "AMArtworkStore.h"
#import "AMLog.h"

// The app's images, views and frames are never changed. Only the pixels a layer draws are swapped for
// sharper ones, so whatever the app computes from image size (zooming, cropping) stays as it was.
static char kHDKey;     // on an app image: the Apple CGImage to draw instead
static char kOursKey;   // marks those CGImages
static __weak UIViewController *gPlayer;
static NSString *gSeen;
static __weak UIImage *gSeenImage;
static NSUInteger gTick;

@interface YTPlayerView : UIView
@end

static id Get(id object, NSString *name) {
    return [object respondsToSelector:NSSelectorFromString(name)] ? [object valueForKey:name] : nil;
}

static NSInteger Pixels(void) {
    CGFloat points = MIN(UIScreen.mainScreen.bounds.size.width, UIScreen.mainScreen.bounds.size.height);
    return MAX(1200, (NSInteger)ceil(points * UIScreen.mainScreen.scale));
}

static BOOL IsCover(UIImage *image) {
    CGImageRef cg = image.CGImage;
    if (!cg || image.images) return NO;
    size_t w = CGImageGetWidth(cg), h = CGImageGetHeight(cg);
    return w >= 300 && w == h;
}

static void Fade(CALayer *layer) {
    CATransition *fade = [CATransition animation];
    fade.duration = 0.2;
    fade.type = kCATransitionFade;
    [layer addAnimation:fade forKey:@"amc"];
}

static BOOL IsOurs(id contents) {
    return contents && objc_getAssociatedObject(contents, &kOursKey) != nil;
}

// The sharper picture for an app image, or nil if none is known.
static id HD(UIImage *image) {
    if (!IsCover(image)) return nil;
    id hd = objc_getAssociatedObject(image, &kHDKey);
    if (hd) return hd;
    UIImage *cover = [AMArtworkStore.shared replacementFor:image];
    if (!cover.CGImage) return nil;
    hd = (__bridge id)cover.CGImage;
    objc_setAssociatedObject(hd, &kOursKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(image, &kHDKey, hd, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return hd;
}

static BOOL IsLarge(UIView *view) {
    return view.bounds.size.width == 0 || view.bounds.size.width >= 200;
}

// The scale at which the sharper picture covers exactly as many points as the app's own. With this,
// even a view that draws at the picture's natural size (not stretched to fit) lays out as before.
static CGFloat HDScale(UIImage *image, id hd) {
    return image.scale * CGImageGetWidth((__bridge CGImageRef)hd) / CGImageGetWidth(image.CGImage);
}

static void Paint(UIImageView *view, BOOL fade) {
    UIImage *image = view.image;
    id hd = IsLarge(view) ? HD(image) : nil;
    id current = view.layer.contents;
    if (hd == current) {
        if (hd && fabs(view.layer.contentsScale - HDScale(image, hd)) > 0.01) view.layer.contentsScale = HDScale(image, hd);
        return;
    }
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    if (hd) {
        if (fade) Fade(view.layer);
        view.layer.contents = hd;
        view.layer.contentsScale = HDScale(image, hd);
    } else if (IsOurs(current)) {
        view.layer.contents = (__bridge id)image.CGImage; // the view now holds a picture we don't know
        view.layer.contentsScale = image.scale;
    }
    [CATransaction commit];
}

static NSArray<UIWindow *> *Windows(void) {
    NSMutableArray *windows = [NSMutableArray array];
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if ([scene isKindOfClass:UIWindowScene.class]) [windows addObjectsFromArray:((UIWindowScene *)scene).windows];
    }
    return windows;
}

#pragma mark - Album page

static id LayerImage(CALayer *layer) {
    id contents = layer.contents;
    return contents && CFGetTypeID((__bridge CFTypeRef)contents) == CGImageGetTypeID() ? contents : nil;
}

// Does not depend on view class names: collects large pictures and all on-screen text.
static void ReadPage(CALayer *layer, CALayer *window, NSMutableArray<CALayer *> *pictures, NSMutableArray *texts) {
    if (layer.hidden || layer.opacity < 0.05) return;
    if ([NSStringFromClass([layer.delegate class]) isEqualToString:@"YTMWatchView"]) return; // the player
    CGRect frame = [layer convertRect:layer.bounds toLayer:window];
    CGFloat width = window.bounds.size.width;
    BOOL onScreen = CGRectIntersectsRect(window.bounds, frame);
    if (onScreen && frame.size.width >= width * 0.4 && frame.size.height >= 200 && LayerImage(layer))
        [pictures addObject:layer];

    id node = Get(layer, @"asyncdisplaykit_node") ?: layer.delegate;
    id text = Get(node, @"attributedText") ?: Get(node, @"attributedString");
    if (onScreen && [text isKindOfClass:NSAttributedString.class] && [text length]) {
        NSString *string = [[[text string] stringByReplacingOccurrencesOfString:@"\uFFFC" withString:@""]
            stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (string.length) [texts addObject:@[@(CGRectGetMidY(frame)), string]];
    }
    for (CALayer *child in layer.sublayers) ReadPage(child, window, pictures, texts);
}

static BOOL Matches(NSString *string, NSString *pattern) {
    return [string rangeOfString:pattern options:NSRegularExpressionSearch | NSCaseInsensitiveSearch].location != NSNotFound;
}

// An album header reads: title, then "Artist • Album|EP|Single • Year" (in one label or several).
static BOOL ReadHeader(NSArray *texts, NSString **title, NSString **artist) {
    NSString *kind = @"^[•\\s]*(album|ep|single)\\b|•\\s*(album|ep|single)\\b";
    for (NSArray *entry in texts) {
        if (!Matches(entry[1], kind)) continue;
        CGFloat row = [entry[0] doubleValue], titleY = -CGFLOAT_MAX;
        NSString *name = nil;
        for (NSString *part in [entry[1] componentsSeparatedByString:@"•"]) {
            NSString *p = [part stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
            if (p.length && !Matches(p, @"^(album|ep|single|(19|20)\\d\\d)$")) { name = p; break; }
        }
        for (NSArray *other in texts) {
            CGFloat y = [other[0] doubleValue];
            if (other != entry && fabs(y - row) < 14 && !name && !Matches(other[1], @"•|^(19|20)\\d\\d$")) name = other[1];
            if (y < row - 14 && y > titleY) { titleY = y; *title = other[1]; }
        }
        *artist = name;
        return *title && name;
    }
    return NO;
}

static void Capture(CALayer *layer, CALayer *window, int depth);

static void HandleAlbumPage(UIWindow *window) {
    NSMutableArray<CALayer *> *pictures = [NSMutableArray array];
    NSMutableArray *texts = [NSMutableArray array];
    ReadPage(window.layer, window.layer, pictures, texts);
    NSString *title = nil, *artist = nil;
    if (!ReadHeader(texts, &title, &artist)) return;

    static NSString *reported;
    BOOL report = ![reported isEqualToString:title];
    reported = title;
    if (report) AMLog(@"album page: %@ - %@, %lu large pictures", artist, title, (unsigned long)pictures.count);

    BOOL found = NO;
    for (CALayer *layer in pictures) {
        UIImageView *view = [layer.delegate isKindOfClass:UIImageView.class] ? (UIImageView *)layer.delegate : nil;
        if (view) {
            UIImage *image = view.image;
            if (report) AMLog(@"  view picture %@@%.0f in %@", NSStringFromCGSize(image.size), image.scale, NSStringFromCGSize(view.bounds.size));
            if (!IsCover(image)) continue;
            found = YES;
            if (HD(image)) { Paint(view, YES); continue; }
            if ([AMArtworkStore.shared learn:image title:title artist:artist duration:0 albumName:nil isAlbum:YES
                                      pixels:Pixels() completion:^(BOOL ok) {}]) AMLog(@"  looking up album cover");
        } else {
            id contents = LayerImage(layer);
            if (IsOurs(contents)) { found = YES; continue; }
            UIImage *image = [UIImage imageWithCGImage:(__bridge CGImageRef)contents];
            if (report) AMLog(@"  layer picture %@ in %@", NSStringFromCGSize(image.size), NSStringFromCGSize(layer.bounds.size));
            if (!IsCover(image)) continue;
            found = YES;
            UIImage *cover = [AMArtworkStore.shared replacementFor:image];
            if (cover.CGImage) {
                id hd = (__bridge id)cover.CGImage;
                objc_setAssociatedObject(hd, &kOursKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                Fade(layer);
                CGFloat scale = layer.contentsScale * CGImageGetWidth(cover.CGImage) / CGImageGetWidth(image.CGImage);
                layer.contents = hd;
                layer.contentsScale = scale;
            } else if ([AMArtworkStore.shared learn:image title:title artist:artist duration:0 albumName:nil isAlbum:YES
                                             pixels:Pixels() completion:^(BOOL ok) {}]) {
                AMLog(@"  looking up album cover");
            }
        }
    }
    // Nothing usable: record the layout without needing a screenshot.
    if (!found && report) {
        AMLog(@"--- album capture ---");
        Capture(window.layer, window.layer, 0);
        AMLog(@"--- end ---");
    }
}

#pragma mark - Layout capture

// Taking a screenshot records what is on screen, to diagnose drawing problems.
static void Capture(CALayer *layer, CALayer *window, int depth) {
    CGRect frame = [layer convertRect:layer.bounds toLayer:window];
    if (frame.size.width >= 100 && frame.size.height >= 100) {
        NSMutableString *line = [NSMutableString stringWithFormat:@"%*s%@/%@ %@", depth, "", layer.class,
                                 [layer.delegate class], NSStringFromCGRect(frame)];
        if (layer.hidden || layer.opacity < 1) [line appendFormat:@" hidden=%d opacity=%.2f", layer.hidden, layer.opacity];
        if (layer.masksToBounds) [line appendString:@" clips"];
        if (!CATransform3DIsIdentity(layer.transform))
            [line appendFormat:@" transform=%@", NSStringFromCGAffineTransform(CATransform3DGetAffineTransform(layer.transform))];
        if (layer.contents && CFGetTypeID((__bridge CFTypeRef)layer.contents) == CGImageGetTypeID()) {
            CGImageRef image = (__bridge CGImageRef)layer.contents;
            [line appendFormat:@" pixels=%zux%zu scale=%.2f gravity=%@ rect=%@", CGImageGetWidth(image),
                CGImageGetHeight(image), layer.contentsScale, layer.contentsGravity, NSStringFromCGRect(layer.contentsRect)];
        }
        if ([layer.delegate isKindOfClass:UIImageView.class]) {
            UIImageView *view = (UIImageView *)layer.delegate;
            [line appendFormat:@" mode=%ld image=%@@%.2f hd=%d", (long)view.contentMode,
                NSStringFromCGSize(view.image.size), view.image.scale,
                IsOurs(layer.contents)];
        }
        AMLog(@"%@", line);
    }
    for (CALayer *child in layer.sublayers) Capture(child, window, depth + 1);
}

#pragma mark - Lock screen

static char kArtKey;      // on the app's artwork: our replacement for it
static char kOursArtKey;  // marks our replacements

static void RefreshLockScreen(void);

// The app's now-playing info with the sharper artwork in place of its own. Returns the info unchanged
// if there is nothing to swap; in that case the cover is looked up and the info is set again later.
// Main thread.
static NSDictionary *WithHDArtwork(NSDictionary *info, BOOL retry) {
    MPMediaItemArtwork *artwork = info[MPMediaItemPropertyArtwork];
    if (!artwork || objc_getAssociatedObject(artwork, &kOursArtKey)) return info;

    MPMediaItemArtwork *ours = objc_getAssociatedObject(artwork, &kArtKey);
    if (!ours) {
        UIImage *image = [artwork imageWithSize:artwork.bounds.size];
        CGImageRef cg = image.CGImage;
        // Only square album art. A video's wide thumbnail is left alone.
        if (!cg || CGImageGetWidth(cg) < 60 || CGImageGetWidth(cg) != CGImageGetHeight(cg)) return info;
        UIImage *cover = [AMArtworkStore.shared replacementFor:image];
        if (!cover.CGImage) {
            NSString *title = info[MPMediaItemPropertyTitle], *line = info[MPMediaItemPropertyArtist];
            if (!title.length || !line.length) return info;
            NSArray *parts = [line componentsSeparatedByString:@" \u2022 "];
            BOOL started = [AMArtworkStore.shared learn:image title:title artist:parts[0]
                duration:[info[MPMediaItemPropertyPlaybackDuration] doubleValue]
                albumName:info[MPMediaItemPropertyAlbumTitle] ?: (parts.count > 1 ? parts[1] : nil)
                isAlbum:NO pixels:Pixels() completion:^(BOOL found) { if (found) RefreshLockScreen(); }];
            if (started) AMLog(@"lock screen: looking up %@ (app artwork %zux%zu)", title,
                               CGImageGetWidth(cg), CGImageGetHeight(cg));
            // The player may be looking up the same cover already; pick up its result.
            else if (retry) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC),
                                           dispatch_get_main_queue(), ^{ RefreshLockScreen(); });
            return info;
        }
        UIImage *full = [UIImage imageWithCGImage:cover.CGImage];
        ours = [[MPMediaItemArtwork alloc] initWithBoundsSize:full.size
                                               requestHandler:^UIImage *(CGSize size) { return full; }];
        objc_setAssociatedObject(ours, &kOursArtKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(artwork, &kArtKey, ours, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        AMLog(@"lock screen: %@ set at %@", info[MPMediaItemPropertyTitle], NSStringFromCGSize(full.size));
    }
    NSMutableDictionary *changed = [info mutableCopy];
    changed[MPMediaItemPropertyArtwork] = ours;
    return changed;
}

static void RefreshLockScreen(void) {
    MPNowPlayingInfoCenter *center = MPNowPlayingInfoCenter.defaultCenter;
    NSDictionary *info = center.nowPlayingInfo;
    if (!info) return;
    NSDictionary *changed = WithHDArtwork(info, NO);
    if (changed != info) center.nowPlayingInfo = changed;
}

#pragma mark - Enlarge bug

// YouTube Music leaves its player at the landscape fullscreen size after the enlarged view is closed,
// so the next covers are drawn far wider than the screen. Put it back to the size of its slot.
static BOOL IsStretched(UIView *player) {
    UIWindow *window = player.window;
    if (!window || window.bounds.size.width > window.bounds.size.height) return NO; // really in landscape
    CGSize size = player.bounds.size, slot = player.superview.bounds.size;
    return size.width > window.bounds.size.width + 8 && size.width > size.height &&
           slot.width >= 100 && slot.width <= window.bounds.size.width + 1;
}

static void Refit(UIView *view, CGSize stale) {
    for (UIView *child in view.subviews) {
        if (fabs(child.bounds.size.width - stale.width) < 2 && fabs(child.bounds.size.height - stale.height) < 2)
            child.frame = view.bounds;
        Refit(child, stale);
    }
}

static void FixStretchedPlayer(UIView *player) {
    if (!IsStretched(player)) return;
    BOOL inCarousel = NO;
    for (UIView *v = player.superview; v; v = v.superview) {
        if (!CATransform3DIsIdentity(v.layer.transform)) return; // an animation or a rotated fullscreen view
        if ([NSStringFromClass(v.class) containsString:@"PlayerCarousel"]) inCarousel = YES;
    }
    if (!inCarousel) return;
    static CFTimeInterval since;
    static int fixes;
    if (CACurrentMediaTime() - since > 2) { since = CACurrentMediaTime(); fixes = 0; }
    if (++fixes > 5) return; // never fight the app in a loop
    CGSize stale = player.bounds.size;
    player.frame = player.superview.bounds;
    [player setNeedsLayout];
    [player layoutIfNeeded];
    Refit(player, stale);
    AMLog(@"enlarge bug: player put back from %@ to %@", NSStringFromCGSize(stale), NSStringFromCGSize(player.bounds.size));
}

#pragma mark - Player and sweep

// A cover wider than the screen is the zoom fault. Record it and every view above it, once per shape.
static void ReportOversize(UIImageView *view) {
    UIWindow *window = view.window;
    if (!window || !IsCover(view.image)) return;
    if ([view convertRect:view.bounds toView:window].size.width <= window.bounds.size.width + 8) return;
    NSMutableString *chain = [NSMutableString string];
    BOOL inPlayer = NO;
    for (UIView *v = view; v && v != window; v = v.superview) {
        CATransform3D t = v.layer.transform;
        [chain appendFormat:@"\n  %@ frame=%@ bounds=%@ scale=%.2f,%.2f mode=%ld clips=%d", v.class,
            NSStringFromCGRect(v.frame), NSStringFromCGRect(v.bounds), t.m11, t.m22, (long)v.contentMode, v.clipsToBounds];
        if ([v isKindOfClass:UIScrollView.class]) {
            UIScrollView *scroll = (UIScrollView *)v;
            [chain appendFormat:@" offset=%@ zoom=%.2f", NSStringFromCGPoint(scroll.contentOffset), scroll.zoomScale];
        }
        if ([NSStringFromClass(v.class) isEqualToString:@"YTMWatchView"]) inPlayer = YES;
    }
    static NSMutableSet *seen;
    if (!seen) seen = [NSMutableSet set];
    if (!inPlayer || seen.count >= 12 || [seen containsObject:chain]) return;
    [seen addObject:chain];
    AMLog(@"oversized cover, hd=%d gravity=%@ drawScale=%.2f image=%@@%.2f%@", IsOurs(view.layer.contents),
        view.layer.contentsGravity, view.layer.contentsScale, NSStringFromCGSize(view.image.size), view.image.scale, chain);
}

// Repaints large covers already on screen, in case the app redrew one.
static void SweepView(UIView *view) {
    if (view.hidden) return;
    if ([view isKindOfClass:NSClassFromString(@"YTPlayerView")]) FixStretchedPlayer(view);
    if ([view isKindOfClass:UIImageView.class] && view.bounds.size.width >= 200) {
        Paint((UIImageView *)view, YES);
        ReportOversize((UIImageView *)view);
    }
    for (UIView *child in view.subviews) SweepView(child);
}

static void Sweep(void) {
    for (UIWindow *window in Windows()) {
        SweepView(window);
        if (gTick % 2 == 0) HandleAlbumPage(window);
    }
}

static UIViewController *FindPlayer(UIViewController *vc) {
    if (!vc) return nil;
    if ([vc isKindOfClass:NSClassFromString(@"YTPlayerViewController")]) return vc;
    for (UIViewController *child in vc.childViewControllers) {
        UIViewController *found = FindPlayer(child);
        if (found) return found;
    }
    return FindPlayer(vc.presentedViewController);
}

// The player's large cover nearest the middle of the screen (the carousel has neighbours).
static void FindCover(UIView *view, UIImageView **best, CGFloat *bestOffset) {
    if (view.hidden || view.alpha < 0.05) return;
    UIWindow *window = view.window;
    if (window && [view isKindOfClass:UIImageView.class] && IsCover(((UIImageView *)view).image)) {
        CGRect frame = [view convertRect:view.bounds toView:window];
        CGPoint middle = CGPointMake(CGRectGetMidX(frame), CGRectGetMidY(frame));
        CGFloat offset = fabs(middle.x - window.bounds.size.width / 2);
        if (frame.size.width >= window.bounds.size.width * 0.55 && CGRectContainsPoint(window.bounds, middle) &&
            offset <= *bestOffset) { *best = (UIImageView *)view; *bestOffset = offset; }
    }
    for (UIView *child in view.subviews) FindCover(child, best, bestOffset);
}

// Looks up the current song's cover if it is not known yet.
static void Check(void) {
    if (!gPlayer.viewIfLoaded.window) {
        for (UIWindow *window in Windows()) {
            UIViewController *found = FindPlayer(window.rootViewController);
            if (found) { gPlayer = found; break; }
        }
    }
    NSDictionary *info = MPNowPlayingInfoCenter.defaultCenter.nowPlayingInfo;
    NSString *title = info[MPMediaItemPropertyTitle], *artistLine = info[MPMediaItemPropertyArtist];
    double duration = [info[MPMediaItemPropertyPlaybackDuration] doubleValue];
    if (!title.length || !artistLine.length) return;
    NSArray *parts = [artistLine componentsSeparatedByString:@" \u2022 "]; // "Artist • Album"
    NSString *albumName = info[MPMediaItemPropertyAlbumTitle] ?: (parts.count > 1 ? parts[1] : nil);

    UIView *root = nil;
    for (UIViewController *vc = gPlayer; vc; vc = vc.parentViewController) {
        if ([NSStringFromClass(vc.class) containsString:@"Watch"]) { root = vc.view; break; }
    }
    UIImageView *center = nil;
    CGFloat offset = CGFLOAT_MAX;
    if (root) FindCover(root, &center, &offset);
    UIImage *image = center.image;
    if (!image || HD(image)) return;

    // Wait until the song and its picture have both stayed put for one tick. A leftover picture
    // from the previous song cannot be mislearned: Apple's covers would not look like it.
    NSString *track = [NSString stringWithFormat:@"%@|%@", parts[0], title];
    BOOL stable = [track isEqualToString:gSeen] && image == gSeenImage;
    gSeen = track;
    gSeenImage = image;
    if (!stable) return;

    [AMArtworkStore.shared learn:image title:title artist:parts[0] duration:duration albumName:albumName
                         isAlbum:NO pixels:Pixels() completion:^(BOOL found) { if (found) { Sweep(); RefreshLockScreen(); } }];
}

%group AMHooks

// Painted in the same turn the app sets the image, so the original is never shown first.
%hook UIImageView
- (void)setImage:(UIImage *)image {
    %orig;
    if (NSThread.isMainThread) Paint(self, NO);
}
- (void)didMoveToWindow {
    %orig;
    if (self.window) Paint(self, NO);
}
- (void)layoutSubviews {
    %orig;
    Paint(self, NO);
}
%end

// UIKit redraws image views on its own (rotation, appearance changes, zoom transitions).
%hook CALayer
- (void)setContents:(id)contents {
    if (contents && NSThread.isMainThread && [self.delegate isKindOfClass:UIImageView.class] && !IsOurs(contents)) {
        UIImageView *view = (UIImageView *)self.delegate;
        UIImage *image = view.image;
        if (image && contents == (__bridge id)image.CGImage && IsLarge(view)) {
            id hd = HD(image);
            if (hd) {
                %orig(hd);
                self.contentsScale = HDScale(image, hd);
                return;
            }
        }
    }
    %orig;
}
- (void)setContentsScale:(CGFloat)scale {
    if (NSThread.isMainThread && [self.delegate isKindOfClass:UIImageView.class] && IsOurs(self.contents)) {
        UIImage *image = ((UIImageView *)self.delegate).image;
        if (image.CGImage) { %orig(HDScale(image, self.contents)); return; }
    }
    %orig;
}
%end

%hook YTPlayerView
- (void)layoutSubviews {
    %orig;
    if (IsStretched(self)) dispatch_async(dispatch_get_main_queue(), ^{ FixStretchedPlayer(self); });
}
%end

%hook MPNowPlayingInfoCenter
- (void)setNowPlayingInfo:(NSDictionary *)info {
    if (NSThread.isMainThread) {
        %orig(WithHDArtwork(info, YES));
        return;
    }
    %orig;
    dispatch_async(dispatch_get_main_queue(), ^{
        NSDictionary *current = self.nowPlayingInfo;
        NSDictionary *changed = current ? WithHDArtwork(current, YES) : current;
        if (changed != current) self.nowPlayingInfo = changed;
    });
}
%end

%end

#pragma mark - Settings

#define kDomain CFSTR("com.local.amcoverart")

// A value written by the Settings panel. The app's sandbox may refuse one way of reading it, so try both.
static id Preference(NSString *key) {
    CFPreferencesAppSynchronize(kDomain);
    id value = CFBridgingRelease(CFPreferencesCopyAppValue((__bridge CFStringRef)key, kDomain));
    return value ?: [NSDictionary dictionaryWithContentsOfFile:
        jbroot(@"/var/mobile/Library/Preferences/com.local.amcoverart.plist")][key];
}

static BOOL Setting(NSString *key, BOOL fallback) {
    id value = Preference(key);
    return [value respondsToSelector:@selector(boolValue)] ? [value boolValue] : fallback;
}

// Read once at launch: force-close the app after changing a switch.
%ctor {
    gAMLogging = Setting(@"logging", YES);
    BOOL enabled = Setting(@"enabled", YES);
    AMLogReset();
    AMLog(@"AMCoverArt 1.2.2 loaded into %@ %@, enabled=%d", NSBundle.mainBundle.bundleIdentifier,
          [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"], enabled);
    if (!enabled) return;
    %init(AMHooks);
    dispatch_async(dispatch_get_main_queue(), ^{
        NSTimer *timer = [NSTimer timerWithTimeInterval:0.3 repeats:YES block:^(NSTimer *t) {
            if (UIApplication.sharedApplication.applicationState != UIApplicationStateActive) return;
            gTick++;
            Sweep();
            Check();
        }];
        [NSRunLoop.mainRunLoop addTimer:timer forMode:NSRunLoopCommonModes];
        [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationUserDidTakeScreenshotNotification
            object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
                AMLog(@"--- capture ---");
                for (UIWindow *window in Windows()) Capture(window.layer, window.layer, 0);
                AMLog(@"--- end ---");
            }];
    });
}
