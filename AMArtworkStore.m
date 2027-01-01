#import "AMArtworkStore.h"
#import "AMMatcher.h"
#import "AMLog.h"
#import <objc/runtime.h>

static const NSUInteger kSearchesPerMinute = 18;  // Apple documents about 20
static const NSUInteger kMaxPairs = 400;
static const double kMaxUnused = 36 * 3600;  // covers not shown for this long are deleted
static const unsigned long long kMaxBytes = 100 * 1024 * 1024;
static const double kSameOriginal = 7;            // mean colour difference (0-255) for "same YouTube cover"
static const double kSameArtwork = 22;            // and for "Apple's cover is the same edition"
enum { kSide = 16 };
static char kPrintKey;

// A tiny RGB copy of the image, for comparing covers at any resolution.
static NSData *Fingerprint(UIImage *image) {
    NSData *cached = objc_getAssociatedObject(image, &kPrintKey);
    if (cached) return cached;
    if (!image.CGImage) return nil;
    uint8_t pixels[kSide * kSide * 4] = {0};
    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    CGContextRef context = CGBitmapContextCreate(pixels, kSide, kSide, 8, kSide * 4, space,
                                                 kCGImageAlphaNoneSkipLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(space);
    if (!context) return nil;
    CGContextSetInterpolationQuality(context, kCGInterpolationHigh);
    CGContextDrawImage(context, CGRectMake(0, 0, kSide, kSide), image.CGImage);
    CGContextRelease(context);
    NSData *print = [NSData dataWithBytes:pixels length:sizeof(pixels)];
    objc_setAssociatedObject(image, &kPrintKey, print, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return print;
}

static double Difference(NSData *a, NSData *b) {
    if (a.length != kSide * kSide * 4 || b.length != a.length) return 255;
    const uint8_t *x = a.bytes, *y = b.bytes;
    long total = 0;
    for (int i = 0; i < kSide * kSide * 4; i++) if (i % 4 != 3) total += labs((long)x[i] - y[i]);
    return total / (double)(kSide * kSide * 3);
}

@implementation AMArtworkStore {
    NSURLSession *_session;
    NSCache *_memory;
    NSString *_dir;
    NSMutableArray<NSDictionary *> *_pairs;   // {p: fingerprint of the original, f: image file, t: last used}
    NSMutableDictionary *_attempts;
    NSMutableArray<NSDate *> *_searches;
}

+ (instancetype)shared {
    static AMArtworkStore *store;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ store = [self new]; });
    return store;
}

- (instancetype)init {
    if ((self = [super init])) {
        NSURLSessionConfiguration *config = NSURLSessionConfiguration.ephemeralSessionConfiguration;
        config.timeoutIntervalForRequest = 12;
        _session = [NSURLSession sessionWithConfiguration:config];
        _memory = [NSCache new];
        _memory.countLimit = 16;
        NSString *caches = NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES).firstObject;
        // A new folder: covers saved by earlier versions may be the wrong edition.
        _dir = [caches stringByAppendingPathComponent:@"AMCoverArt2"];
        [NSFileManager.defaultManager removeItemAtPath:[caches stringByAppendingPathComponent:@"AMCoverArt"] error:NULL];
        [NSFileManager.defaultManager createDirectoryAtPath:_dir withIntermediateDirectories:YES attributes:nil error:NULL];
        _pairs = [NSMutableArray arrayWithContentsOfFile:[_dir stringByAppendingPathComponent:@"pairs.plist"]]
            ?: [NSMutableArray array];
        _attempts = [NSMutableDictionary dictionary];
        _searches = [NSMutableArray array];
        [self prune];
        [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidReceiveMemoryWarningNotification
            object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) { [self->_memory removeAllObjects]; }];
    }
    return self;
}

- (void)save {
    [_pairs writeToFile:[_dir stringByAppendingPathComponent:@"pairs.plist"] atomically:YES];
}

// Deletes covers that are old or over the limits, and any file no pair refers to.
- (void)prune {
    NSFileManager *files = NSFileManager.defaultManager;
    NSMutableDictionary *sizes = [NSMutableDictionary dictionary];
    for (NSString *name in [files contentsOfDirectoryAtPath:_dir error:NULL]) {
        if ([name isEqualToString:@"pairs.plist"]) continue;
        sizes[name] = @([[files attributesOfItemAtPath:[_dir stringByAppendingPathComponent:name] error:NULL] fileSize]);
    }
    NSMutableArray *dated = [NSMutableArray array];
    for (NSDictionary *pair in _pairs) {
        NSMutableDictionary *entry = [pair mutableCopy];
        if (!entry[@"t"]) entry[@"t"] = [NSDate date]; // saved by an earlier version: starts counting now
        [dated addObject:entry];
    }
    _pairs = [AMKeptPairs(dated, sizes, [NSDate date], kMaxUnused, kMaxBytes, kMaxPairs) mutableCopy];
    NSMutableSet *unused = [NSMutableSet setWithArray:sizes.allKeys];
    for (NSDictionary *pair in _pairs) [unused removeObject:pair[@"f"]];
    for (NSString *name in unused) [files removeItemAtPath:[_dir stringByAppendingPathComponent:name] error:NULL];
    if (unused.count) AMLog(@"cache: removed %lu unused files, %lu covers kept", (unsigned long)unused.count, (unsigned long)_pairs.count);
    [self save];
}

- (NSInteger)pairFor:(NSData *)print {
    NSInteger best = -1;
    double bestDifference = kSameOriginal;
    for (NSInteger i = 0; i < (NSInteger)_pairs.count; i++) {
        double d = Difference(print, _pairs[i][@"p"]);
        if (d <= bestDifference) { best = i; bestDifference = d; }
    }
    return best;
}

- (UIImage *)replacementFor:(UIImage *)original {
    NSData *print = Fingerprint(original);
    NSInteger index = print ? [self pairFor:print] : -1;
    if (index < 0) return nil;
    NSString *file = _pairs[index][@"f"];
    if (-[_pairs[index][@"t"] timeIntervalSinceNow] > 3600) { // saved at most once an hour per cover
        NSMutableDictionary *used = [_pairs[index] mutableCopy];
        used[@"t"] = [NSDate date];
        _pairs[index] = used;
        [self save];
    }
    UIImage *cover = [_memory objectForKey:file];
    if (!cover) {
        cover = [UIImage imageWithContentsOfFile:[_dir stringByAppendingPathComponent:file]];
        if (!cover.CGImage) return nil;
        [_memory setObject:cover forKey:file];
    }
    // Keep the original's size in points, so the app's layout and zooming are unaffected.
    CGFloat scale = original.scale * CGImageGetWidth(cover.CGImage) / CGImageGetWidth(original.CGImage);
    return [UIImage imageWithCGImage:cover.CGImage scale:scale orientation:UIImageOrientationUp];
}

- (void)remember:(NSData *)print data:(NSData *)data {
    NSString *file = [NSUUID.UUID.UUIDString stringByAppendingPathExtension:@"jpg"];
    if (![data writeToFile:[_dir stringByAppendingPathComponent:file] atomically:YES]) return;
    NSInteger old = [self pairFor:print];
    if (old >= 0) [self removePair:old];
    [_pairs addObject:@{@"p": print, @"f": file, @"t": [NSDate date]}];
    [self prune];
}

- (void)removePair:(NSInteger)index {
    [NSFileManager.defaultManager removeItemAtPath:[_dir stringByAppendingPathComponent:_pairs[index][@"f"]] error:NULL];
    [_pairs removeObjectAtIndex:index];
}

- (BOOL)maySearch {
    while (_searches.count && -_searches.firstObject.timeIntervalSinceNow > 60) [_searches removeObjectAtIndex:0];
    if (_searches.count >= kSearchesPerMinute) return NO;
    [_searches addObject:[NSDate date]];
    return YES;
}

// Calls back on the main thread with nil data for any failure.
- (void)get:(NSURL *)url group:(dispatch_group_t)group then:(void (^)(NSData *data))then {
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
    if ([url.host isEqualToString:@"music.apple.com"]) // the desktop page carries its results in the HTML
        [request setValue:@"Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
            forHTTPHeaderField:@"User-Agent"];
    if (group) dispatch_group_enter(group);
    [[_session dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        NSInteger status = [response isKindOfClass:NSHTTPURLResponse.class] ? ((NSHTTPURLResponse *)response).statusCode : 0;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (status != 200) AMLog(@"%@: HTTP %ld", url.host, (long)status);
            then(!error && status == 200 ? data : nil);
            if (group) dispatch_group_leave(group);
        });
    }] resume];
}

static NSURL *ImageURL(NSString *art, NSInteger pixels) {
    NSString *side = [NSString stringWithFormat:@"%ld", (long)pixels];
    NSString *text = [art stringByReplacingOccurrencesOfString:@"100x100bb"
                                                    withString:[NSString stringWithFormat:@"%@x%@bb", side, side]];
    NSDictionary *fields = @{@"{w}": side, @"{h}": side, @"{c}": @"bb", @"{f}": @"jpg"};
    for (NSString *field in fields) text = [text stringByReplacingOccurrencesOfString:field withString:fields[field]];
    return [NSURL URLWithString:text];
}

- (BOOL)learn:(UIImage *)original title:(NSString *)title artist:(NSString *)artist duration:(double)duration
    albumName:(NSString *)albumName isAlbum:(BOOL)isAlbum pixels:(NSInteger)pixels completion:(void (^)(BOOL))completion {
    NSData *print = Fingerprint(original);
    if (!print) return NO;
    NSString *key = [NSString stringWithFormat:@"%@|%@|%d|%lu", artist, title, isAlbum, (unsigned long)print.hash];
    NSDate *last = _attempts[key];
    if (last && -last.timeIntervalSinceNow < 60) return NO;
    if (![self maySearch]) return NO;
    _attempts[key] = [NSDate date];
    NSDate *started = [NSDate date];

    // Search the API and the website together, then compare what each found with the original.
    NSMutableArray *fromPage = [NSMutableArray array], *fromAPI = [NSMutableArray array];
    dispatch_group_t searches = dispatch_group_create();
    NSString *region = NSLocale.currentLocale.countryCode ?: @"US";
    NSString *term = AMSearchTerm(title, artist);

    NSURLComponents *api = [NSURLComponents componentsWithString:@"https://itunes.apple.com/search"];
    api.queryItems = @[
        [NSURLQueryItem queryItemWithName:@"term" value:term],
        [NSURLQueryItem queryItemWithName:@"media" value:@"music"],
        [NSURLQueryItem queryItemWithName:@"entity" value:isAlbum ? @"album" : @"song"],
        [NSURLQueryItem queryItemWithName:@"limit" value:@"25"],
        [NSURLQueryItem queryItemWithName:@"country" value:region],
    ];
    [self get:api.URL group:searches then:^(NSData *data) {
        id json = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
        NSArray *results = [json isKindOfClass:NSDictionary.class] ? json[@"results"] : nil;
        if ([results isKindOfClass:NSArray.class])
            [fromAPI addObjectsFromArray:AMCandidates(results, title, artist, duration, albumName, isAlbum)];
    }];

    NSURLComponents *web = [NSURLComponents componentsWithString:
        [NSString stringWithFormat:@"https://music.apple.com/%@/search", region.lowercaseString]];
    web.queryItems = @[[NSURLQueryItem queryItemWithName:@"term" value:term]];
    [self get:web.URL group:searches then:^(NSData *data) {
        if (data) [fromPage addObjectsFromArray:
            AMCandidates(AMItemsFromPage(data, isAlbum), title, artist, duration, albumName, isAlbum)];
    }];

    dispatch_group_notify(searches, dispatch_get_main_queue(), ^{
        NSMutableArray *candidates = [NSMutableArray array];
        for (NSUInteger i = 0; i < MAX(fromAPI.count, fromPage.count) && candidates.count < 10; i++) {
            if (i < fromAPI.count) [candidates addObject:fromAPI[i]];
            if (i < fromPage.count) [candidates addObject:fromPage[i]];
        }
        [self choose:candidates print:print pixels:pixels label:title started:started completion:completion];
    });
    return YES;
}

- (void)choose:(NSArray<NSString *> *)candidates print:(NSData *)print pixels:(NSInteger)pixels
         label:(NSString *)label started:(NSDate *)started completion:(void (^)(BOOL))completion {
    NSMutableDictionary<NSNumber *, NSNumber *> *differences = [NSMutableDictionary dictionary];
    dispatch_group_t thumbnails = dispatch_group_create();
    [candidates enumerateObjectsUsingBlock:^(NSString *art, NSUInteger i, BOOL *stop) {
        [self get:ImageURL(art, 100) group:thumbnails then:^(NSData *data) {
            UIImage *image = data ? [UIImage imageWithData:data] : nil;
            if (image) differences[@(i)] = @(Difference(print, Fingerprint(image)));
        }];
    }];
    dispatch_group_notify(thumbnails, dispatch_get_main_queue(), ^{
        NSInteger best = -1;
        double bestDifference = 255;
        // Earlier candidates match the metadata better, so a later one must look clearly closer.
        for (NSUInteger i = 0; i < candidates.count; i++) {
            NSNumber *d = differences[@(i)];
            if (d && d.doubleValue < bestDifference - 1) { best = i; bestDifference = d.doubleValue; }
        }
        AMLog(@"%@: %lu candidates, closest differs by %.1f", label, (unsigned long)candidates.count, bestDifference);
        if (best < 0 || bestDifference > kSameArtwork) { completion(NO); return; }
        [self get:ImageURL(candidates[best], pixels) group:nil then:^(NSData *data) {
            if (data && [UIImage imageWithData:data]) {
                [self remember:print data:data];
                AMLog(@"%@: cover ready after %.0f ms", label, -started.timeIntervalSinceNow * 1000);
                completion(YES);
            } else {
                completion(NO);
            }
        }];
    });
}
@end
