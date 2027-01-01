#import <Foundation/Foundation.h>

// artworkUrl100 of every result that safely matches, best first, without duplicates.
// For albums, pass album = YES. Pass duration = 0 and albumName = nil when unknown.
NSArray<NSString *> *AMCandidates(NSArray *results, NSString *title, NSString *artist, double duration,
                                  NSString *albumName, BOOL album);
NSString *AMSearchTerm(NSString *title, NSString *artist);

// Songs or albums embedded in a music.apple.com search page, shaped like iTunes Search results.
// artworkUrl100 is then a template containing {w}, {h}, {c} and {f}.
NSArray<NSDictionary *> *AMItemsFromPage(NSData *page, BOOL album);

// Finds the album title and artist among the texts around a header cover. rows are @[@(midY), string].
// Returns @[title, artist], or nil if this does not look like an album header.
// Which saved covers to keep. Each pair is @{@"f": file, @"t": date last used, ...}. Drops pairs unused for
// longer than maxAge or whose file is gone, then the least recently used until count and bytes fit.
// sizes maps file name to byte count.
NSArray<NSDictionary *> *AMKeptPairs(NSArray<NSDictionary *> *pairs, NSDictionary<NSString *, NSNumber *> *sizes,
                                     NSDate *now, double maxAge, unsigned long long maxBytes, NSUInteger maxCount);

NSArray<NSString *> *AMAlbumHeader(NSArray<NSArray *> *rows, double coverMiddle, double coverHeight);
