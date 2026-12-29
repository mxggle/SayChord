#import "SCMediaTarget.h"
#import <dlfcn.h>
#import <unistd.h>

// MediaRemote is a private macOS interface. Resolve it only on demand and
// decline unsupported routes rather than synthesizing a global play/pause key.
@protocol SCPlayerClient
- (int)processIdentifier;
@end
@protocol SCPlayerRoute
- (id<SCPlayerClient>)client;
@end
@protocol SCRemoteRequest
+ (id<SCPlayerRoute>)localNowPlayingPlayerPath;
- (instancetype)initWithPlayerPath:(id)path;
- (void)sendCommand:(unsigned)command options:(id)options queue:(dispatch_queue_t)queue completion:(void (^)(id))completion;
@end

static Class requestClass(void) {
    static Class cls;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        if (dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_LAZY | RTLD_LOCAL)) {
            Class candidate = NSClassFromString(@"MRNowPlayingRequest");
            if ([candidate respondsToSelector:@selector(localNowPlayingPlayerPath)] &&
                [candidate instancesRespondToSelector:@selector(initWithPlayerPath:)] &&
                [candidate instancesRespondToSelector:@selector(sendCommand:options:queue:completion:)]) cls = candidate;
        }
    });
    return cls;
}

@implementation SCMediaTarget {
    NSObject<SCPlayerRoute> *_route;
}

+ (instancetype)currentTarget {
    @try {
        NSObject<SCPlayerRoute> *route = (id)[(Class<SCRemoteRequest>)requestClass() localNowPlayingPlayerPath];
        if (route.client.processIdentifier <= 0 || route.client.processIdentifier == getpid()) return nil;
        SCMediaTarget *target = [SCMediaTarget new];
        target->_route = route;
        target->_pid = route.client.processIdentifier;
        return target;
    } @catch (NSException *exception) { return nil; }
}

- (BOOL)stillCurrent {
    SCMediaTarget *other = [SCMediaTarget currentTarget];
    @try { return other && self.pid == other.pid && [_route isEqual:other->_route]; }
    @catch (NSException *exception) { return NO; }
}

- (BOOL)send:(unsigned)command {
    @try {
        if (!self.stillCurrent) return NO;
        id<SCRemoteRequest> request = [(id<SCRemoteRequest>)[requestClass() alloc] initWithPlayerPath:_route];
        if (!request) return NO;
        dispatch_semaphore_t completed = dispatch_semaphore_create(0);
        __block BOOL sent = NO;
        [request sendCommand:command options:nil queue:dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0)
                 completion:^(id result) {
            @try { sent = result && ![result valueForKey:@"error"] && [[result valueForKey:@"sendError"] unsignedIntValue] == 0; }
            @catch (NSException *exception) { sent = NO; }
            dispatch_semaphore_signal(completed);
        }];
        return dispatch_semaphore_wait(completed, dispatch_time(DISPATCH_TIME_NOW, 400 * NSEC_PER_MSEC)) == 0 && sent;
    } @catch (NSException *exception) { return NO; }
}
// Dedicated commands only. A toggle could start an already paused player.
- (BOOL)pause { return [self send:1]; }
- (BOOL)resume { return [self send:0]; }
@end
