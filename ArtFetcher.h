#import <UIKit/UIKit.h>

// Call from the main thread; completion also runs on the main thread.
@interface HQArtFetcher : NSObject
+ (instancetype)shared;
- (void)artForTitle:(NSString *)title artist:(NSString *)artist
           duration:(NSInteger)duration key:(NSString *)key
         completion:(void (^)(UIImage *image))completion;
- (void)cancel;
@end
