#import <UIKit/UIKit.h>
#import <MediaPlayer/MediaPlayer.h>

#define ART_SIZE @"3000x3000bb"

@interface YTMNowPlayingViewController : UIViewController
@end

static NSDictionary *gLastInfo;      // newest untouched info from YTM
static CFTimeInterval gLastInfoTime;
static NSString *gKey;               // current track
static UIImage *gArt;                // HQ art for gKey, or nil
static __weak UIViewController *gPlayer;
static __weak UIImageView *gOverlay;

#pragma mark - Matching

static NSString *Norm(NSString *s) {
    s = [[s ?: @"" stringByFoldingWithOptions:NSDiacriticInsensitiveSearch | NSCaseInsensitiveSearch
                                       locale:nil] lowercaseString];
    s = [s stringByReplacingOccurrencesOfString:@"[\\(\\[【].*?[\\)\\]】]|\\s(feat|ft)\\.? .*$"
                                     withString:@""
                                        options:NSRegularExpressionSearch
                                          range:NSMakeRange(0, s.length)];
    NSCharacterSet *junk = [[NSCharacterSet alphanumericCharacterSet] invertedSet];
    return [[s componentsSeparatedByCharactersInSet:junk] componentsJoinedByString:@""];
}

static BOOL Overlaps(NSString *a, NSString *b) {
    return a.length && b.length && ([a containsString:b] || [b containsString:a]);
}

// A remix or live cut must not match the studio version, and vice versa
static BOOL SameVersion(NSString *a, NSString *b) {
    for (NSString *w in @[@"remix", @"live", @"acoustic", @"instrumental"]) {
        NSString *re = [NSString stringWithFormat:@"\\b%@\\b", w];
        NSStringCompareOptions o = NSRegularExpressionSearch | NSCaseInsensitiveSearch;
        BOOL x = [a rangeOfString:re options:o].location != NSNotFound;
        BOOL y = [b rangeOfString:re options:o].location != NSNotFound;
        if (x != y) return NO;
    }
    return YES;
}

static NSString *BestArtURL(NSArray *results, NSString *title, NSString *artist,
                            NSString *album, double duration) {
    NSString *best = nil;
    int bestScore = 0;
    for (NSDictionary *r in results) {
        if (!Overlaps(Norm(r[@"trackName"]), Norm(title))) continue;
        if (!Overlaps(Norm(r[@"artistName"]), Norm(artist))) continue;
        if (!SameVersion(title, r[@"trackName"] ?: @"")) continue;
        int score = 1;
        if ([Norm(r[@"trackName"]) isEqualToString:Norm(title)]) score += 3;
        if (Overlaps(Norm(r[@"collectionName"]), Norm(album))) score += 4;
        if (duration > 0 && fabs([r[@"trackTimeMillis"] doubleValue] / 1000 - duration) < 3) score += 2;
        if (score > bestScore && r[@"artworkUrl100"]) {
            bestScore = score;
            best = r[@"artworkUrl100"];
        }
    }
    return [best stringByReplacingOccurrencesOfString:@"100x100bb" withString:ART_SIZE];
}

#pragma mark - Fetching

static void Search(NSString *title, NSString *artist, NSString *album, double duration,
                   NSString *country, void (^done)(UIImage *)) {
    NSURLComponents *c = [NSURLComponents componentsWithString:@"https://itunes.apple.com/search"];
    c.queryItems = @[
        [NSURLQueryItem queryItemWithName:@"term" value:[NSString stringWithFormat:@"%@ %@", artist, title]],
        [NSURLQueryItem queryItemWithName:@"media" value:@"music"],
        [NSURLQueryItem queryItemWithName:@"entity" value:@"song"],
        [NSURLQueryItem queryItemWithName:@"limit" value:@"25"],
        [NSURLQueryItem queryItemWithName:@"country" value:country]];
    [[NSURLSession.sharedSession dataTaskWithURL:c.URL completionHandler:^(NSData *data, NSURLResponse *res, NSError *err) {
        NSDictionary *json = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        NSString *url = BestArtURL(json[@"results"], title, artist, album, duration);
        if (!url) { done(nil); return; }
        [[NSURLSession.sharedSession dataTaskWithURL:[NSURL URLWithString:url]
                                   completionHandler:^(NSData *img, NSURLResponse *r2, NSError *e2) {
            done(img ? [UIImage imageWithData:img] : nil);
        }] resume];
    }] resume];
}

#pragma mark - In-app overlay

static void FindArtView(UIView *v, UIView **best) {
    if (v.hidden || v.alpha < 0.1 || v == gOverlay) return;
    CGSize s = v.bounds.size;
    if ([v isKindOfClass:UIImageView.class] && ((UIImageView *)v).image &&
        s.width >= 200 && fabs(s.width / s.height - 1) < 0.05 &&
        s.width > (*best).bounds.size.width) *best = v;
    for (UIView *sub in v.subviews) FindArtView(sub, best);
}

static void ApplyOverlay(void) {
    UIViewController *vc = gPlayer;
    if (!vc) return;
    UIImage *art;
    @synchronized (NSProcessInfo.processInfo) { art = gArt; }
    if (!art) { [gOverlay removeFromSuperview]; return; }

    UIView *target = nil;
    FindArtView(vc.view, &target);
    if (!target) return;
    UIImageView *o = gOverlay;
    if (o.superview != target) {
        [o removeFromSuperview];
        o = [[UIImageView alloc] initWithFrame:target.bounds];
        o.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        o.contentMode = UIViewContentModeScaleAspectFill;
        o.clipsToBounds = YES;
        [target addSubview:o];
        gOverlay = o;
    }
    o.image = art;
}

%hook YTMNowPlayingViewController
- (void)viewDidLayoutSubviews {
    %orig;
    gPlayer = self;
    ApplyOverlay();
}
%end

#pragma mark - Now Playing (metadata source + lock screen)

static NSDictionary *WithArt(NSDictionary *info, UIImage *art) {
    NSMutableDictionary *m = [info mutableCopy];
    m[MPMediaItemPropertyArtwork] = [[MPMediaItemArtwork alloc] initWithBoundsSize:art.size
        requestHandler:^UIImage *(CGSize size) { return art; }];
    return m;
}

static void ArtReady(NSString *key, UIImage *art) {
    dispatch_async(dispatch_get_main_queue(), ^{
        NSDictionary *info;
        CFTimeInterval age;
        @synchronized (NSProcessInfo.processInfo) {
            if (![key isEqualToString:gKey]) return;   // track already changed
            gArt = art;
            info = gLastInfo;
            age = CACurrentMediaTime() - gLastInfoTime;
        }
        // Push again, moving elapsed time forward so the scrubber does not jump back
        NSMutableDictionary *m = [info mutableCopy];
        NSNumber *t = m[MPNowPlayingInfoPropertyElapsedPlaybackTime];
        if (t) m[MPNowPlayingInfoPropertyElapsedPlaybackTime] =
            @(t.doubleValue + age * [m[MPNowPlayingInfoPropertyPlaybackRate] doubleValue]);
        [MPNowPlayingInfoCenter defaultCenter].nowPlayingInfo = m;
        ApplyOverlay();
    });
}

%hook MPNowPlayingInfoCenter
- (void)setNowPlayingInfo:(NSDictionary *)info {
    NSString *title = info[MPMediaItemPropertyTitle];
    NSString *artist = info[MPMediaItemPropertyArtist];
    if (!title.length || !artist.length) { %orig; return; }

    static NSCache *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ cache = [NSCache new]; cache.countLimit = 10; });

    NSString *key = [NSString stringWithFormat:@"%@|%@", title, artist];
    BOOL isNew;
    UIImage *art;
    @synchronized (NSProcessInfo.processInfo) {
        isNew = ![key isEqualToString:gKey];
        gKey = key;
        gArt = [cache objectForKey:key];
        art = gArt;
        gLastInfo = [info copy];
        gLastInfoTime = CACurrentMediaTime();
    }

    %orig(art ? WithArt(info, art) : info);
    if (!isNew) return;
    dispatch_async(dispatch_get_main_queue(), ^{ ApplyOverlay(); });
    if (art) return;

    NSString *album = info[MPMediaItemPropertyAlbumTitle];
    double duration = [info[MPMediaItemPropertyPlaybackDuration] doubleValue];
    NSString *country = [[NSLocale currentLocale] objectForKey:NSLocaleCountryCode] ?: @"US";
    void (^found)(UIImage *) = ^(UIImage *img) {
        if (!img) return;
        [cache setObject:img forKey:key];
        ArtReady(key, img);
    };
    Search(title, artist, album, duration, country, ^(UIImage *img) {
        if (img || [country isEqualToString:@"US"]) found(img);
        else Search(title, artist, album, duration, @"US", found);
    });
}
%end
