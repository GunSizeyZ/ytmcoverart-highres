#import <Foundation/Foundation.h>

// Returns the artworkUrl100 of the best iTunes Search result, or nil if none is a safe match.
// Pass duration = 0 when unknown.
NSString *AMBestArtworkURL(NSArray *results, NSString *title, NSString *artist, double duration);
NSString *AMSearchTerm(NSString *title, NSString *artist);
