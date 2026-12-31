#import "ArtFetcher.h"

@interface YTPlayerViewController : UIViewController
@property (nonatomic, retain) UIImageView *hqArtView;
@property (nonatomic, copy) NSString *hqKey;
- (void)hq_refresh;
- (void)hq_layout;
@end

// KVC that never throws on a missing selector
static id Get(id obj, NSString *name) {
    return [obj respondsToSelector:NSSelectorFromString(name)] ? [obj valueForKey:name] : nil;
}

// Only the watch / now playing screen, not inline previews elsewhere
static BOOL InMusicPlayer(UIView *view) {
    for (UIResponder *r = view; r; r = r.nextResponder) {
        NSString *n = NSStringFromClass(r.class);
        if ([n hasPrefix:@"YTMWatch"] || [n hasPrefix:@"YTMNowPlaying"]) return YES;
    }
    return NO;
}

%hook YTPlayerViewController
%property (nonatomic, retain) UIImageView *hqArtView;
%property (nonatomic, copy) NSString *hqKey;

- (void)playbackController:(id)controller didActivateVideo:(id)video withPlaybackData:(id)data {
    %orig;
    // Once right away, once later in case the metadata wasn't ready
    __weak YTPlayerViewController *weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf hq_refresh]; });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{ [weakSelf hq_refresh]; });
}

- (void)viewDidLayoutSubviews {
    %orig;
    [self hq_layout];
}

%new
- (void)hq_refresh {
    if (!InMusicPlayer(self.view)) return;

    id response = Get(self, @"contentPlayerResponse") ?: Get(self, @"playerResponse");
    id details = Get(Get(response, @"playerData"), @"videoDetails");
    NSString *title = Get(details, @"title");
    NSString *artist = Get(details, @"author");
    NSInteger length = [Get(details, @"lengthSeconds") integerValue];

    // Songs have square thumbnails; music videos are 16:9 and must be left alone
    NSArray *thumbs = Get(Get(details, @"thumbnail"), @"thumbnailsArray");
    id thumb = thumbs.lastObject;
    double w = [Get(thumb, @"width") doubleValue], h = [Get(thumb, @"height") doubleValue];
    BOOL song = title.length && artist.length && h > 0 && fabs(w / h - 1.0) < 0.05;

    NSString *key = song ? [NSString stringWithFormat:@"%@|%@|%ld", artist, title, (long)length] : nil;
    if (key == self.hqKey || [key isEqualToString:self.hqKey]) return;

    self.hqKey = key;
    self.hqArtView.image = nil;   // show the original until the new art is ready
    [self hq_layout];
    if (!key) { [[HQArtFetcher shared] cancel]; return; }

    __weak YTPlayerViewController *weakSelf = self;
    [[HQArtFetcher shared] artForTitle:title artist:artist duration:length key:key completion:^(UIImage *image) {
        YTPlayerViewController *me = weakSelf;
        if (!me || ![me.hqKey isEqualToString:key]) return;
        if (!me.hqArtView) {
            UIImageView *v = [UIImageView new];
            v.contentMode = UIViewContentModeScaleAspectFill;
            v.clipsToBounds = YES;
            v.layer.cornerRadius = 8;
            v.userInteractionEnabled = NO;   // taps and swipes pass through
            me.hqArtView = v;
            [me.view addSubview:v];
        }
        [UIView transitionWithView:me.hqArtView duration:0.2 options:UIViewAnimationOptionTransitionCrossDissolve
                        animations:^{ me.hqArtView.image = image; } completion:nil];
        [me hq_layout];
        NSLog(@"[HQArt] shown %@ in %@", key, NSStringFromCGRect(me.hqArtView.frame));
    }];
}

%new
- (void)hq_layout {
    UIImageView *v = self.hqArtView;
    if (!v) return;
    CGSize s = self.view.bounds.size;
    CGFloat side = MIN(s.width, s.height);
    v.frame = CGRectMake((s.width - side) / 2, (s.height - side) / 2, side, side);
    // Hidden without art, during ads, and in the miniplayer
    BOOL ad = [Get(self, @"isPlayingAd") boolValue];
    v.hidden = !v.image || side < 150 || ad;
    if (self.view.subviews.lastObject != v) [self.view bringSubviewToFront:v];
}
%end
