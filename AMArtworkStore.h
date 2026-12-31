#import <UIKit/UIKit.h>

@interface AMArtworkStore : NSObject
+ (instancetype)shared;
// Call on the main thread. The completion runs on the main thread; image is nil when there is no safe match.
// A newer call cancels the previous one, whose completion is then never run.
- (void)artworkForTitle:(NSString *)title artist:(NSString *)artist duration:(double)duration
              pixelSize:(NSInteger)pixels completion:(void (^)(UIImage *image))completion;
@end
