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

NSString *AMBestArtworkURL(NSArray *results, NSString *title, NSString *artist, double duration) {
    NSString *wantTitle = Normalize(CleanTitle(title));
    NSArray *wantArtists = ArtistParts(artist);
    if (!wantTitle.length || !wantArtists.count) return nil;

    NSString *best = nil;
    double bestScore = -1;
    for (NSDictionary *r in results) {
        if (![r isKindOfClass:NSDictionary.class]) continue;
        NSString *track = r[@"trackName"], *by = r[@"artistName"], *art = r[@"artworkUrl100"];
        if (![track isKindOfClass:NSString.class] || ![by isKindOfClass:NSString.class] ||
            ![art isKindOfClass:NSString.class]) continue;

        if (![Normalize(CleanTitle(track)) isEqualToString:wantTitle]) continue;
        if (![Versions(track) isEqualToSet:Versions(title)]) continue;

        // At least one credited artist must be identical (no substring matches).
        NSMutableSet *common = [NSMutableSet setWithArray:ArtistParts(by)];
        [common intersectSet:[NSSet setWithArray:wantArtists]];
        if (!common.count) continue;

        double score = common.count;
        double length = [r[@"trackTimeMillis"] doubleValue] / 1000.0;
        if (duration > 0 && length > 0) {
            double diff = fabs(duration - length);
            if (diff > 15) continue;
            score += (15 - diff) / 3;
        }
        // Prefer the original release over compilations.
        if ([r[@"collectionArtistName"] isEqual:@"Various Artists"]) score -= 3;
        if (score > bestScore) { bestScore = score; best = art; }
    }
    return best;
}
