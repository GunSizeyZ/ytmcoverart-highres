#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import "AMArtworkStore.h"

// Private classes, reduced to what is used here (names as in YTMusicUltimate's headers).
@interface YTIVideoDetails : NSObject
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) NSString *author;
@end
@interface YTIPlayerResponse : NSObject
@property (nonatomic, readonly) YTIVideoDetails *videoDetails;
@end
@interface YTPlayerResponse : NSObject
@property (nonatomic, readonly) YTIPlayerResponse *playerData;
@end
@interface YTPlayerViewController : UIViewController
@property (nonatomic, readonly) YTPlayerResponse *playerResponse;
@property (nonatomic, readonly) CGFloat currentVideoTotalMediaTime;
- (void)amc_loadTrack:(NSUInteger)attempt token:(NSUInteger)token;
@end

static __weak YTPlayerViewController *gPlayer;
static __weak UIView *gTarget;
static UIImageView *gOverlay;
static UIImage *gArtwork;
static NSUInteger gToken;

// The controller that holds the whole player page.
static UIView *PlayerRoot(void) {
    for (UIViewController *vc = gPlayer; vc; vc = vc.parentViewController) {
        if ([NSStringFromClass(vc.class) containsString:@"Watch"]) return vc.view;
    }
    return gPlayer.view.superview;
}

// Width in window points if the view can be the large square cover, otherwise 0.
static CGFloat CoverWidth(UIView *view) {
    UIWindow *window = view.window;
    if (!window) return 0;
    CGSize size = view.bounds.size;
    if (size.height <= 0 || fabs(size.width / size.height - 1) > 0.05) return 0;
    CGRect frame = [view convertRect:view.bounds toView:window];
    if (frame.size.width < 200 || frame.size.width < window.bounds.size.width * 0.55) return 0;
    if (!CGRectContainsPoint(window.bounds, CGPointMake(CGRectGetMidX(frame), CGRectGetMidY(frame)))) return 0;
    for (UIView *v = view; v; v = v.superview) if (v.hidden || v.alpha < 0.05) return 0;

    BOOL showsImage = [view isKindOfClass:UIImageView.class] ? ((UIImageView *)view).image != nil
                                                             : view.layer.contents != nil;
    return showsImage || [NSStringFromClass(view.class) containsString:@"Thumbnail"] ? frame.size.width : 0;
}

static void FindCover(UIView *view, UIView **best, CGFloat *bestWidth) {
    if (view == gOverlay || view.hidden) return;
    CGFloat width = CoverWidth(view);
    if (width > 0 && width >= *bestWidth) { *best = view; *bestWidth = width; }
    for (UIView *child in view.subviews) FindCover(child, best, bestWidth);
}

static void Apply(void) {
    if (!gArtwork) { gOverlay.hidden = YES; return; }

    UIView *target = gTarget;
    if (!target || gOverlay.superview != target || CoverWidth(target) == 0) {
        UIView *found = nil;
        CGFloat width = 0;
        UIView *root = PlayerRoot();
        if (root) FindCover(root, &found, &width);
        if (!found) { gOverlay.hidden = YES; return; } // video mode or mini player
        gTarget = target = found;
    }

    if (!gOverlay) {
        gOverlay = [UIImageView new];
        gOverlay.contentMode = UIViewContentModeScaleAspectFill;
        gOverlay.clipsToBounds = YES;
        gOverlay.userInteractionEnabled = NO;
        gOverlay.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    }
    if (gOverlay.superview != target) [target addSubview:gOverlay];
    else [target bringSubviewToFront:gOverlay];
    gOverlay.frame = target.bounds;
    gOverlay.layer.cornerRadius = target.layer.cornerRadius;
    gOverlay.image = gArtwork;
    gOverlay.hidden = NO;
}

// Overwritten for each track, to diagnose a cover that does not appear.
static void Report(NSString *title, NSString *artist) {
    UIView *root = PlayerRoot();
    SEL dump = NSSelectorFromString(@"recursiveDescription");
    NSString *tree = [root respondsToSelector:dump] ? [root valueForKey:@"recursiveDescription"] : @"(no player view)";
    NSString *text = [NSString stringWithFormat:@"track: %@ - %@\nApple Music match: %@\noverlay visible: %@\n\n%@\n",
        artist, title, gArtwork ? @"yes" : @"no", gOverlay.window && !gOverlay.hidden ? @"yes" : @"no", tree];
    NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    [text writeToFile:[docs stringByAppendingPathComponent:@"AMCoverArt-report.txt"]
           atomically:YES encoding:NSUTF8StringEncoding error:NULL];
}

%hook YTPlayerViewController
- (void)playbackController:(id)controller didActivateVideo:(id)video withPlaybackData:(id)data {
    %orig;
    gPlayer = self;
    gArtwork = nil;          // never show the previous song's art
    gOverlay.hidden = YES;
    [self amc_loadTrack:0 token:++gToken];
}

%new
- (void)amc_loadTrack:(NSUInteger)attempt token:(NSUInteger)token {
    if (token != gToken) return;
    YTIVideoDetails *details = self.playerResponse.playerData.videoDetails;
    double duration = self.currentVideoTotalMediaTime;

    // Metadata and duration can arrive shortly after activation.
    if ((!details.title.length || !details.author.length || duration <= 0) && attempt < 8) {
        __weak YTPlayerViewController *weakSelf = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [weakSelf amc_loadTrack:attempt + 1 token:token];
        });
        return;
    }
    if (!details.title.length || !details.author.length) return;

    CGFloat points = MIN(UIScreen.mainScreen.bounds.size.width, UIScreen.mainScreen.bounds.size.height);
    NSInteger pixels = MAX(1200, (NSInteger)ceil(points * UIScreen.mainScreen.scale));

    [AMArtworkStore.shared artworkForTitle:details.title artist:details.author duration:duration
                                 pixelSize:pixels completion:^(UIImage *image) {
        if (token != gToken) return;
        gArtwork = image;
        Apply();
        // The player may still be building or animating its thumbnail.
        for (NSNumber *delay in @[@0.4, @1.2, @3.0]) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay.doubleValue * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                if (token != gToken) return;
                Apply();
                if (delay.doubleValue > 2) Report(details.title, details.author);
            });
        }
    }];
}
%end

%hook YTMWatchViewController
- (void)viewDidLayoutSubviews {
    %orig;
    Apply();
}
%end

%hook YTMNowPlayingViewController
- (void)viewDidLayoutSubviews {
    %orig;
    Apply();
}
%end
