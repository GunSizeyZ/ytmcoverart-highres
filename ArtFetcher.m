#import "ArtFetcher.h"

static NSString *const kMapKey = @"YTMHQArtURLs";
static NSString *const kArtSize = @"1400x1400bb";   // 3000x3000bb also works

static NSString *Norm(NSString *s) {
    NSString *f = [s stringByFoldingWithOptions:NSCaseInsensitiveSearch | NSDiacriticInsensitiveSearch | NSWidthInsensitiveSearch locale:nil];
    NSCharacterSet *junk = NSCharacterSet.alphanumericCharacterSet.invertedSet;
    return [[f componentsSeparatedByCharactersInSet:junk] componentsJoinedByString:@""];
}

// Drops "(...)", "[...]" and trailing "feat. X"
static NSString *Base(NSString *title) {
    NSString *s = [title stringByReplacingOccurrencesOfString:@"\\s*[\\(\\[][^\\)\\]]*[\\)\\]]|\\s+(feat\\.|ft\\.)\\s.*$"
        withString:@"" options:NSRegularExpressionSearch | NSCaseInsensitiveSearch range:NSMakeRange(0, title.length)];
    return Norm(s).length ? s : title;
}

static NSString *PrimaryArtist(NSString *artist) {
    NSString *s = [artist stringByReplacingOccurrencesOfString:@" - Topic" withString:@""];
    return [s componentsSeparatedByCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@",&•"]].firstObject;
}

static NSString *BestArtwork(NSArray *results, NSString *title, NSString *artist, NSInteger duration) {
    NSString *wantBase = Norm(Base(title)), *wantFull = Norm(title), *wantArtist = Norm(PrimaryArtist(artist));
    NSString *best = nil;
    NSInteger bestScore = NSIntegerMin;
    for (NSDictionary *r in results) {
        NSString *name = r[@"trackName"], *who = r[@"artistName"], *art = r[@"artworkUrl100"];
        if (!name || !who || !art || !wantArtist.length) continue;
        NSString *gotArtist = Norm(who);
        if (![Norm(Base(name)) isEqualToString:wantBase]) continue;
        if (![gotArtist containsString:wantArtist] && ![wantArtist containsString:gotArtist]) continue;

        NSInteger score = 0;
        if (duration > 0) {
            NSInteger diff = labs((long)([r[@"trackTimeMillis"] integerValue] / 1000 - duration));
            if (diff > 15) continue;
            score += diff <= 2 ? 4 : (diff <= 6 ? 2 : 0);
        }
        if ([Norm(name) isEqualToString:wantFull]) score += 4;
        if ([gotArtist isEqualToString:wantArtist]) score += 2;
        if ([r[@"collectionArtistName"] isEqual:@"Various Artists"]) score -= 3;
        if (score > bestScore) { bestScore = score; best = art; }
    }
    return best;
}

@implementation HQArtFetcher {
    NSURLSession *_session;
    NSURLSessionDataTask *_task;
    NSCache<NSString *, UIImage *> *_images;
    NSMutableSet<NSString *> *_misses;
    NSUInteger _generation;
}

+ (instancetype)shared {
    static HQArtFetcher *s;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ s = [self new]; });
    return s;
}

- (instancetype)init {
    if ((self = [super init])) {
        NSURLSessionConfiguration *c = NSURLSessionConfiguration.defaultSessionConfiguration;
        NSURL *dir = [[NSFileManager.defaultManager URLsForDirectory:NSCachesDirectory inDomains:NSUserDomainMask].firstObject URLByAppendingPathComponent:@"YTMHQArt"];
        c.URLCache = [[NSURLCache alloc] initWithMemoryCapacity:4 << 20 diskCapacity:100 << 20 directoryURL:dir];
        c.requestCachePolicy = NSURLRequestReturnCacheDataElseLoad;
        c.timeoutIntervalForRequest = 10;
        _session = [NSURLSession sessionWithConfiguration:c];
        _images = [NSCache new];
        _images.countLimit = 8;
        _misses = [NSMutableSet set];
    }
    return self;
}

- (void)cancel {
    _generation++;
    [_task cancel];
    _task = nil;
}

// Runs a request; drops the result if a newer track has taken over.
- (void)get:(NSURL *)url then:(void (^)(NSData *data))then {
    NSUInteger gen = _generation;
    _task = [_session dataTaskWithURL:url completionHandler:^(NSData *data, NSURLResponse *resp, NSError *error) {
        BOOL ok = !error && [(NSHTTPURLResponse *)resp statusCode] == 200;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (gen != self->_generation) return;
            if (!ok) NSLog(@"[HQArt] request failed: %@ %@", url, error);
            then(ok ? data : nil);
        });
    }];
    [_task resume];
}

- (void)download:(NSString *)art key:(NSString *)key completion:(void (^)(UIImage *))completion {
    NSURL *url = [NSURL URLWithString:[art stringByReplacingOccurrencesOfString:@"100x100bb" withString:kArtSize]];
    [self get:url then:^(NSData *data) {
        if (!data) return;
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            UIImage *image = [[UIImage imageWithData:data] imageByPreparingForDisplay];
            dispatch_async(dispatch_get_main_queue(), ^{
                if (!image) return;
                [self->_images setObject:image forKey:key];
                completion(image);
            });
        });
    }];
}

- (void)search:(NSArray *)countries title:(NSString *)title artist:(NSString *)artist
      duration:(NSInteger)duration key:(NSString *)key completion:(void (^)(UIImage *))completion {
    if (!countries.count) {
        NSLog(@"[HQArt] no match: %@ - %@", artist, title);
        [_misses addObject:key];
        return;
    }
    NSURLComponents *u = [NSURLComponents componentsWithString:@"https://itunes.apple.com/search"];
    NSString *term = [NSString stringWithFormat:@"%@ %@", PrimaryArtist(artist), Base(title)];
    u.queryItems = @[
        [NSURLQueryItem queryItemWithName:@"term" value:term],
        [NSURLQueryItem queryItemWithName:@"entity" value:@"song"],
        [NSURLQueryItem queryItemWithName:@"limit" value:@"15"],
        [NSURLQueryItem queryItemWithName:@"country" value:countries.firstObject],
    ];
    [self get:u.URL then:^(NSData *data) {
        NSDictionary *json = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        if (![json isKindOfClass:NSDictionary.class]) return;   // network error: retry next play
        NSString *art = BestArtwork(json[@"results"], title, artist, duration);
        if (!art) {
            [self search:[countries subarrayWithRange:NSMakeRange(1, countries.count - 1)]
                   title:title artist:artist duration:duration key:key completion:completion];
            return;
        }
        NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
        NSDictionary *old = [d dictionaryForKey:kMapKey];
        NSMutableDictionary *map = old.count < 500 ? [NSMutableDictionary dictionaryWithDictionary:old ?: @{}] : [NSMutableDictionary dictionary];
        map[key] = art;
        [d setObject:map forKey:kMapKey];
        [self download:art key:key completion:completion];
    }];
}

- (void)artForTitle:(NSString *)title artist:(NSString *)artist duration:(NSInteger)duration
                key:(NSString *)key completion:(void (^)(UIImage *))completion {
    [self cancel];
    UIImage *cached = [_images objectForKey:key];
    if (cached) { completion(cached); return; }
    if ([_misses containsObject:key]) return;

    NSString *known = [NSUserDefaults.standardUserDefaults dictionaryForKey:kMapKey][key];
    if (known) { [self download:known key:key completion:completion]; return; }

    NSString *region = NSLocale.currentLocale.countryCode ?: @"US";
    NSArray *countries = [region isEqualToString:@"US"] ? @[@"US"] : @[region, @"US"];
    [self search:countries title:title artist:artist duration:duration key:key completion:completion];
}
@end
