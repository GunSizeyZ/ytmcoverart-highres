#import "AMMatcher.h"
#include <math.h>

static NSString *Replace(NSString *s, NSString *pattern, NSString *with) {
    NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:pattern
        options:NSRegularExpressionCaseInsensitive error:NULL];
    return [re stringByReplacingMatchesInString:s options:0 range:NSMakeRange(0, s.length) withTemplate:with];
}

// Drops noise such as "(Official Audio)" and "feat. X", but keeps words that name another recording.
static NSString *CleanTitle(NSString *title) {
    NSString *s = title ?: @"";
    s = Replace(s, @"[\\(\\[](?:feat\\.?|ft\\.?|with |official|lyric|audio|visuali[sz]er|m/?v\\b)[^\\)\\]]*[\\)\\]]", @"");
    s = Replace(s, @"\\s*(?:\\(|\\[|- )(?:\\d{4} )?remaster(?:ed)?[^\\)\\]]*[\\)\\]]?", @"");
    s = Replace(s, @"\\s(?:feat\\.|ft\\.)\\s.*$", @"");
    return [s stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
}

static NSString *CleanArtist(NSString *artist) {
    return Replace(artist ?: @"", @"\\s*-\\s*Topic$", @"");
}

// Lowercase, no diacritics, letters and digits of any script only.
static NSString *Normalize(NSString *s) {
    s = [[s ?: @"" lowercaseString] stringByFoldingWithOptions:NSDiacriticInsensitiveSearch | NSWidthInsensitiveSearch
                                                        locale:[NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"]];
    s = [s stringByReplacingOccurrencesOfString:@"đ" withString:@"d"];
    return Replace(s, @"[^\\p{L}\\p{M}\\p{N}]+", @"");
}

static NSSet *Versions(NSString *s) {
    NSMutableSet *found = [NSMutableSet set];
    for (NSString *word in @[@"remix", @"live", @"acoustic", @"instrumental", @"karaoke", @"sped up", @"slowed", @"demo", @"cover"]) {
        NSString *pattern = [NSString stringWithFormat:@"[\\(\\[\\-][^\\)\\]]*\\b%@\\b", word];
        if ([s rangeOfString:pattern options:NSRegularExpressionSearch | NSCaseInsensitiveSearch].location != NSNotFound)
            [found addObject:word];
    }
    return found;
}

static NSArray *ArtistParts(NSString *artist) {
    NSString *s = Replace(CleanArtist(artist), @"\\s*(?:,|&| and | x | feat\\.? | ft\\.? )\\s*", @"\n");
    NSMutableArray *parts = [NSMutableArray array];
    for (NSString *part in [s componentsSeparatedByString:@"\n"]) {
        NSString *n = Normalize(part);
        if (n.length) [parts addObject:n];
    }
    return parts;
}

NSString *AMSearchTerm(NSString *title, NSString *artist) {
    NSString *first = [[CleanArtist(artist) componentsSeparatedByString:@","] firstObject];
    return [NSString stringWithFormat:@"%@ %@", first, CleanTitle(title)];
}

static NSString *AlbumName(NSString *name) {
    return Normalize(CleanTitle(Replace(name ?: @"", @"\\s+-\\s+(?:single|ep)$", @"")));
}

NSArray<NSString *> *AMCandidates(NSArray *results, NSString *title, NSString *artist, double duration,
                                  NSString *albumName, BOOL album) {
    NSString *wantTitle = album ? AlbumName(title) : Normalize(CleanTitle(title));
    NSArray *wantArtists = ArtistParts(artist);
    if (!wantTitle.length || !wantArtists.count) return @[];

    NSMutableArray<NSArray *> *scored = [NSMutableArray array];
    for (NSDictionary *r in results) {
        if (![r isKindOfClass:NSDictionary.class]) continue;
        NSString *name = r[album ? @"collectionName" : @"trackName"], *by = r[@"artistName"], *art = r[@"artworkUrl100"];
        if (![name isKindOfClass:NSString.class] || ![by isKindOfClass:NSString.class] ||
            ![art isKindOfClass:NSString.class]) continue;

        if (![(album ? AlbumName(name) : Normalize(CleanTitle(name))) isEqualToString:wantTitle]) continue;
        if (![Versions(name) isEqualToSet:Versions(title)]) continue;

        // At least one credited artist must be identical (no substring matches).
        NSMutableSet *common = [NSMutableSet setWithArray:ArtistParts(by)];
        [common intersectSet:[NSSet setWithArray:wantArtists]];
        if (!common.count) continue;

        double score = common.count;
        double length = [r[@"trackTimeMillis"] doubleValue] / 1000.0;
        if (!album && duration > 0 && length > 0) {
            double diff = fabs(duration - length);
            if (diff > 15) continue;
            score += (15 - diff) / 3;
        }
        NSString *collection = r[@"collectionName"];
        if (albumName.length && [collection isKindOfClass:NSString.class] &&
            [AlbumName(collection) isEqualToString:AlbumName(albumName)]) score += 6;
        if ([r[@"trackExplicitness"] isEqual:@"explicit"]) score += 0.5;
        if ([r[@"collectionArtistName"] isEqual:@"Various Artists"]) score -= 3;
        [scored addObject:@[@(score), art]];
    }
    [scored sortWithOptions:NSSortStable usingComparator:^NSComparisonResult(NSArray *a, NSArray *b) {
        return [b[0] compare:a[0]];
    }];
    NSMutableArray *urls = [NSMutableArray array];
    for (NSArray *entry in scored) if (![urls containsObject:entry[1]]) [urls addObject:entry[1]];
    return urls;
}

// The page layout is undocumented, so look for song-shaped objects anywhere in its JSON.
static void CollectItems(id node, NSString *wanted, BOOL inSection, NSMutableArray *items) {
    if ([node isKindOfClass:NSArray.class]) {
        for (id child in node) CollectItems(child, wanted, inSection, items);
        return;
    }
    if (![node isKindOfClass:NSDictionary.class]) return;
    NSDictionary *d = node;

    id sectionID = d[@"id"];
    if (d[@"items"] && [sectionID isKindOfClass:NSString.class])
        inSection = [sectionID rangeOfString:wanted options:NSCaseInsensitiveSearch].location != NSNotFound;

    id title = d[@"title"], titleLinks = d[@"titleLinks"];
    if (!title && [titleLinks isKindOfClass:NSArray.class] && [titleLinks count] &&
        [titleLinks[0] isKindOfClass:NSDictionary.class]) title = titleLinks[0][@"title"];
    id links = d[@"subtitleLinks"], art = d[@"artwork"], descriptor = d[@"contentDescriptor"];
    id dictionary = [art isKindOfClass:NSDictionary.class] ? art[@"dictionary"] : nil;
    id url = [dictionary isKindOfClass:NSDictionary.class] ? dictionary[@"url"] : nil;
    id kind = [descriptor isKindOfClass:NSDictionary.class] ? descriptor[@"kind"] : nil;
    BOOL isWanted = kind ? [kind isEqual:wanted] : inSection;

    if (isWanted && [title isKindOfClass:NSString.class] && [url isKindOfClass:NSString.class] &&
        [links isKindOfClass:NSArray.class]) {
        NSMutableArray *names = [NSMutableArray array];
        for (id link in links) {
            id name = [link isKindOfClass:NSDictionary.class] ? link[@"title"] : nil;
            if ([name isKindOfClass:NSString.class]) [names addObject:name];
        }
        id duration = d[@"duration"];
        [items addObject:@{
            @"trackName": title,
            @"collectionName": [wanted isEqual:@"album"] ? title : @"",
            @"artistName": [names componentsJoinedByString:@", "],
            @"artworkUrl100": url,
            @"trackTimeMillis": [duration isKindOfClass:NSNumber.class] ? duration : @0,
        }];
    }
    for (id child in d.allValues) CollectItems(child, wanted, inSection, items);
}

NSArray<NSDictionary *> *AMItemsFromPage(NSData *page, BOOL album) {
    NSString *html = [[NSString alloc] initWithData:page encoding:NSUTF8StringEncoding];
    if (!html) return @[];
    NSRange marker = [html rangeOfString:@"id=\"serialized-server-data\""];
    if (marker.location == NSNotFound) return @[];
    NSUInteger from = NSMaxRange(marker);
    NSRange open = [html rangeOfString:@">" options:0 range:NSMakeRange(from, html.length - from)];
    if (open.location == NSNotFound) return @[];
    from = NSMaxRange(open);
    NSRange close = [html rangeOfString:@"</script>" options:0 range:NSMakeRange(from, html.length - from)];
    if (close.location == NSNotFound) return @[];

    NSData *json = [[html substringWithRange:NSMakeRange(from, close.location - from)] dataUsingEncoding:NSUTF8StringEncoding];
    id root = [NSJSONSerialization JSONObjectWithData:json options:0 error:NULL];
    NSMutableArray *items = [NSMutableArray array];
    CollectItems(root, album ? @"album" : @"song", NO, items);
    return items;
}

NSArray<NSString *> *AMAlbumHeader(NSArray<NSArray *> *rows, double coverMiddle, double coverHeight) {
    // The row with a year, below the cover, anchors the header: "Artist • EP • 2024".
    double datedY = -1;
    for (NSArray *row in rows) {
        double y = [[row objectAtIndex:0] doubleValue];
        if (y > coverMiddle && y < coverMiddle + coverHeight && (datedY < 0 || y < datedY) &&
            [[row objectAtIndex:1] rangeOfString:@"(^|• *)(19|20)\\d\\d *$" options:NSRegularExpressionSearch].location != NSNotFound)
            datedY = y;
    }
    if (datedY < 0) return nil;

    NSString *artist = nil, *title = nil, *above = nil;
    double titleY = -1, aboveY = -1;
    NSSet *kinds = [NSSet setWithObjects:@"album", @"ep", @"single", nil];
    for (NSArray *row in rows) {
        double y = [[row objectAtIndex:0] doubleValue];
        NSString *text = [row objectAtIndex:1];
        if (fabs(y - datedY) < 14) { // same line as the year, possibly split into several texts
            for (NSString *piece in [text componentsSeparatedByString:@"•"]) {
                NSString *part = [piece stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
                if (!artist && part.length && ![kinds containsObject:part.lowercaseString] &&
                    [part rangeOfString:@"^(19|20)\\d\\d$" options:NSRegularExpressionSearch].location == NSNotFound)
                    artist = part;
            }
        } else if (y < datedY && y > coverMiddle && y > titleY) {
            titleY = y; title = text;
        } else if (y < coverMiddle && y > aboveY) {
            aboveY = y; above = text;
        }
    }
    if (!artist) artist = above; // older layout: artist above the cover
    return title && artist ? [NSArray arrayWithObjects:title, artist, nil] : nil;
}

static NSInteger AMNewestFirst(id a, id b, void *context) {
    return [(NSDate *)[b objectForKey:@"t"] compare:[a objectForKey:@"t"]];
}

NSArray<NSDictionary *> *AMKeptPairs(NSArray<NSDictionary *> *pairs, NSDictionary<NSString *, NSNumber *> *sizes,
                                     NSDate *now, double maxAge, unsigned long long maxBytes, NSUInteger maxCount) {
    NSMutableArray *kept = [NSMutableArray array];
    unsigned long long total = 0;
    for (NSDictionary *pair in [pairs sortedArrayUsingFunction:AMNewestFirst context:NULL]) {
        NSNumber *size = [sizes objectForKey:[pair objectForKey:@"f"]];
        if (!size || [now timeIntervalSinceDate:[pair objectForKey:@"t"]] > maxAge) continue;
        if ([kept count] >= maxCount || total + [size unsignedLongLongValue] > maxBytes) break;
        total += [size unsignedLongLongValue];
        [kept addObject:pair];
    }
    return kept;
}
