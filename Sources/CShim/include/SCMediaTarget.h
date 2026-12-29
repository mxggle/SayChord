#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN
/// A single local macOS Now Playing route. Commands never target another player.
@interface SCMediaTarget : NSObject
+ (nullable instancetype)currentTarget;
@property(nonatomic, readonly) int pid;
@property(nonatomic, readonly) BOOL stillCurrent;
- (BOOL)pause;
- (BOOL)resume;
@end
NS_ASSUME_NONNULL_END
