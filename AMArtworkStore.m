#import "AMArtworkStore.h"
#import "AMMatcher.h"
#import <ImageIO/ImageIO.h>

static const NSTimeInterval kDebounce = 0.35;      // ignore tracks that are skipped past
static const NSTimeInterval kMissTTL = 86400;      // retry unmatched songs after a day
static const NSUInteger kSearchesPerMinute = 18;   // Apple documents about 20
static const unsigned long long kDiskLimit = 100 * 1024 * 1024;

@implementation AMArtworkStore {
    NSURLSession *_session;
    NSCache *_memory;
    NSString *_dir;
    NSMutableDictionary *_misses;
    NSMutableArray<NSDate *> *_searches;
    NSDate *_blockedUntil;
    NSURLSessionDataTask *_task;
    NSUInteger _generation;   // main thread only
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
        _memory.countLimit = 20;
        NSString *caches = NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES).firstObject;
        _dir = [caches stringByAppendingPathComponent:@"AMCoverArt"];
        [NSFileManager.defaultManager createDirectoryAtPath:_dir withIntermediateDirectories:YES attributes:nil error:NULL];
        _misses = [NSMutableDictionary dictionary];
        _searches = [NSMutableArray array];
        [self prune];
    }
    return self;
}

- (NSString *)pathForKey:(NSString *)key {
    uint64_t hash = 1469598103934665603ULL; // FNV-1a, stable across launches
    for (const unsigned char *p = (const unsigned char *)key.UTF8String; *p; p++) hash = (hash ^ *p) * 1099511628211ULL;
    return [_dir stringByAppendingPathComponent:[NSString stringWithFormat:@"%016llx.jpg", hash]];
}

- (void)prune {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSArray *keys = @[NSURLContentModificationDateKey, NSURLFileSizeKey];
        NSArray<NSURL *> *files = [NSFileManager.defaultManager contentsOfDirectoryAtURL:[NSURL fileURLWithPath:self->_dir]
            includingPropertiesForKeys:keys options:0 error:NULL];
        files = [files sortedArrayUsingComparator:^NSComparisonResult(NSURL *a, NSURL *b) {
            NSDate *x = nil, *y = nil;
            [a getResourceValue:&x forKey:NSURLContentModificationDateKey error:NULL];
            [b getResourceValue:&y forKey:NSURLContentModificationDateKey error:NULL];
            return [y compare:x]; // newest first
        }];
        unsigned long long total = 0;
        for (NSURL *file in files) {
            NSNumber *size = nil;
            [file getResourceValue:&size forKey:NSURLFileSizeKey error:NULL];
            total += size.unsignedLongLongValue;
            if (total > kDiskLimit) [NSFileManager.defaultManager removeItemAtURL:file error:NULL];
        }
    });
}

// Decodes off the main thread at no more than the size needed.
static UIImage *Decode(NSData *data, NSInteger pixels) {
    if (!data.length) return nil;
    CGImageSourceRef source = CGImageSourceCreateWithData((__bridge CFDataRef)data, NULL);
    if (!source) return nil;
    NSDictionary *options = @{
        (id)kCGImageSourceCreateThumbnailFromImageAlways: @YES,
        (id)kCGImageSourceShouldCacheImmediately: @YES,
        (id)kCGImageSourceThumbnailMaxPixelSize: @(pixels),
    };
    CGImageRef cg = CGImageSourceCreateThumbnailAtIndex(source, 0, (__bridge CFDictionaryRef)options);
    CFRelease(source);
    if (!cg) return nil;
    UIImage *image = [UIImage imageWithCGImage:cg];
    CGImageRelease(cg);
    return image;
}

- (void)artworkForTitle:(NSString *)title artist:(NSString *)artist duration:(double)duration
              pixelSize:(NSInteger)pixels completion:(void (^)(UIImage *))completion {
    NSUInteger generation = ++_generation;
    [_task cancel];
    _task = nil;

    NSString *key = [NSString stringWithFormat:@"%@|%@|%.0f|%ld", artist, title, duration, (long)pixels];
    UIImage *cached = [_memory objectForKey:key];
    if (cached) { completion(cached); return; }
    NSDate *miss = _misses[key];
    if (miss && -miss.timeIntervalSinceNow < kMissTTL) { completion(nil); return; }

    NSString *path = [self pathForKey:key];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        UIImage *image = Decode([NSData dataWithContentsOfFile:path], pixels);
        dispatch_async(dispatch_get_main_queue(), ^{
            if (generation != self->_generation) return;
            if (image) {
                [self->_memory setObject:image forKey:key];
                completion(image);
                return;
            }
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kDebounce * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                if (generation != self->_generation) return;
                NSString *region = NSLocale.currentLocale.countryCode ?: @"US";
                NSArray *stores = [region isEqualToString:@"US"] ? @[@"US"] : @[region, @"US"];
                [self searchStores:stores index:0 key:key title:title artist:artist duration:duration
                            pixels:pixels generation:generation completion:completion];
            });
        });
    });
}

- (BOOL)maySearch {
    if (_blockedUntil.timeIntervalSinceNow > 0) return NO;
    while (_searches.count && -_searches.firstObject.timeIntervalSinceNow > 60) [_searches removeObjectAtIndex:0];
    if (_searches.count >= kSearchesPerMinute) return NO;
    [_searches addObject:[NSDate date]];
    return YES;
}

// Runs a GET and calls back on the main thread, unless a newer track has replaced this one.
- (void)get:(NSURL *)url generation:(NSUInteger)generation then:(void (^)(NSData *data, NSInteger status))then {
    _task = [_session dataTaskWithURL:url completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        NSInteger status = [response isKindOfClass:NSHTTPURLResponse.class] ? ((NSHTTPURLResponse *)response).statusCode : 0;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (generation == self->_generation) then(error ? nil : data, status);
        });
    }];
    [_task resume];
}

- (void)searchStores:(NSArray *)stores index:(NSUInteger)index key:(NSString *)key title:(NSString *)title
              artist:(NSString *)artist duration:(double)duration pixels:(NSInteger)pixels
          generation:(NSUInteger)generation completion:(void (^)(UIImage *))completion {
    if (index >= stores.count) {
        _misses[key] = [NSDate date];
        completion(nil);
        return;
    }
    if (![self maySearch]) { completion(nil); return; } // not cached, so it is retried later

    NSURLComponents *url = [NSURLComponents componentsWithString:@"https://itunes.apple.com/search"];
    url.queryItems = @[
        [NSURLQueryItem queryItemWithName:@"term" value:AMSearchTerm(title, artist)],
        [NSURLQueryItem queryItemWithName:@"media" value:@"music"],
        [NSURLQueryItem queryItemWithName:@"entity" value:@"song"],
        [NSURLQueryItem queryItemWithName:@"limit" value:@"15"],
        [NSURLQueryItem queryItemWithName:@"country" value:stores[index]],
    ];
    [self get:url.URL generation:generation then:^(NSData *data, NSInteger status) {
        if (status == 403 || status == 429) {
            self->_blockedUntil = [NSDate dateWithTimeIntervalSinceNow:120];
            completion(nil);
            return;
        }
        if (status != 200 || !data) { completion(nil); return; } // network error: do not cache
        id json = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
        NSArray *results = [json isKindOfClass:NSDictionary.class] ? json[@"results"] : nil;
        NSString *art = [results isKindOfClass:NSArray.class] ? AMBestArtworkURL(results, title, artist, duration) : nil;
        if (!art) {
            [self searchStores:stores index:index + 1 key:key title:title artist:artist duration:duration
                        pixels:pixels generation:generation completion:completion];
            return;
        }
        NSString *size = [NSString stringWithFormat:@"%ldx%ldbb", (long)pixels, (long)pixels];
        NSURL *imageURL = [NSURL URLWithString:[art stringByReplacingOccurrencesOfString:@"100x100bb" withString:size]];
        [self get:imageURL generation:generation then:^(NSData *bytes, NSInteger code) {
            if (code != 200 || !bytes) { completion(nil); return; }
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                UIImage *image = Decode(bytes, pixels);
                if (image) [bytes writeToFile:[self pathForKey:key] atomically:YES];
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (generation != self->_generation) return;
                    if (image) [self->_memory setObject:image forKey:key];
                    completion(image);
                });
            });
        }];
    }];
}
@end
