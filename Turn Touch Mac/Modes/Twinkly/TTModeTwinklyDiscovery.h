//
//  TTModeTwinklyDiscovery.h
//  Turn Touch Mac
//
//  Created by Samuel Clay on 11/28/26.
//  Copyright © 2026 Turn Touch. All rights reserved.
//
//  Finds Twinkly lights on the local network. Twinkly answers a UDP broadcast
//  of "\x01discover" on port 5555; it does not advertise over Bonjour. When
//  nothing answers the broadcast, every address on the local /24 is asked for
//  its unauthenticated /xled/v1/gestalt description instead.
//

#import <Foundation/Foundation.h>
#import "TTModeTwinklyDevice.h"

NS_ASSUME_NONNULL_BEGIN

@interface TTModeTwinklyDiscovery : NSObject

// Completion runs on the main queue with one device per light, deduplicated by MAC address.
// knownAddresses are probed directly as well, so saved lights are found even when
// broadcasts are filtered.
+ (void)discoverWithKnownAddresses:(NSArray<NSString *> *)knownAddresses
                        completion:(void (^)(NSArray<TTModeTwinklyDevice *> *devices))completion;

+ (NSArray<NSString *> *)localSubnetPrefixes;

@end

NS_ASSUME_NONNULL_END
