#import <UIKit/UIKit.h>

@interface AMArtworkStore : NSObject
+ (instancetype)shared;
// Main thread. The Apple Music image learned for this original cover, sized like it, or nil.
- (UIImage *)replacementFor:(UIImage *)original;
// Main thread. Finds the Apple Music edition that looks like the original and remembers the pair.
// Returns NO if it could not start or an earlier attempt is still fresh.
- (BOOL)learn:(UIImage *)original title:(NSString *)title artist:(NSString *)artist duration:(double)duration
    albumName:(NSString *)albumName isAlbum:(BOOL)isAlbum pixels:(NSInteger)pixels completion:(void (^)(BOOL found))completion;
@end
