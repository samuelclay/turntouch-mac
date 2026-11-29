//
//  TTModeTwinklyDevice.h
//  Turn Touch Mac
//
//  Created by Samuel Clay on 11/28/26.
//  Copyright © 2026 Turn Touch. All rights reserved.
//
//  One Twinkly light on the local network, controlled through its local
//  HTTP API (http://<ip>/xled/v1/...). Twinkly authenticates with a local
//  challenge/response login and keeps only one valid token per device, so
//  tokens are never persisted: a 401 triggers a fresh login and one retry.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

extern NSString *const TTTwinklyErrorDomain;

// Effect dictionaries are {"id": NSString, "name": NSString}.
// Identifiers: "movie:<unique_id>" (a movie saved on the light),
// "effect:<index>" (a built-in effect), or "playlist" (the saved playlist).
extern NSString *const kTwinklyEffectId;
extern NSString *const kTwinklyEffectName;

typedef void (^TTTwinklyCompletion)(NSError * _Nullable error);

@interface TTModeTwinklyDevice : NSObject

// Persisted
@property (nonatomic, copy) NSString *identifier;      // MAC address, lowercase
@property (nonatomic, copy) NSString *ipAddress;
@property (nonatomic, copy) NSString *name;
@property (nonatomic, copy, nullable) NSString *productCode;
@property (nonatomic) NSInteger ledCount;
@property (nonatomic, copy, nullable) NSString *lastOnMode;
@property (nonatomic, copy) NSArray<NSDictionary *> *effects;
@property (nonatomic, copy, nullable) NSString *groupId;   // "twinkly:<uid>" for a Twinkly sync group

// Live state, refreshed from the light
@property (nonatomic, copy, nullable) NSString *ledMode;
@property (nonatomic, copy, nullable) NSString *currentEffectName;
@property (nonatomic, copy, nullable) NSString *currentEffectId;
@property (nonatomic) NSInteger brightness;
@property (nonatomic) BOOL reachable;
@property (nonatomic) BOOL checked;     // A request has finished since launch
@property (nonatomic) BOOL stateKnown;

+ (nullable instancetype)deviceWithDictionary:(NSDictionary *)dictionary;
+ (nullable instancetype)deviceWithGestalt:(NSDictionary *)gestalt ipAddress:(NSString *)ipAddress;
- (NSDictionary *)dictionary;
- (NSString *)shortName;
- (BOOL)isOn;

+ (NSString *)kindForEffectId:(NSString *)effectId;
+ (NSString *)displayNameForEffect:(NSDictionary *)effect;
+ (NSArray<NSDictionary *> *)sortedEffects:(NSArray<NSDictionary *> *)effects;

// Unauthenticated device information, used for discovery.
+ (void)fetchGestaltAtAddress:(NSString *)ipAddress
                      timeout:(NSTimeInterval)timeout
                   completion:(void (^)(NSDictionary * _Nullable gestalt, NSError * _Nullable error))completion;

// Commands. Completions run on the main queue.
- (void)refreshStateWithCompletion:(nullable TTTwinklyCompletion)completion;
- (void)fetchEffectsWithCompletion:(nullable TTTwinklyCompletion)completion;
// Twinkly sync group membership, then effects.
- (void)fetchDetailsWithCompletion:(nullable TTTwinklyCompletion)completion;
- (void)turnOnWithCompletion:(nullable TTTwinklyCompletion)completion;
- (void)turnOffWithCompletion:(nullable TTTwinklyCompletion)completion;
- (void)adjustBrightnessBy:(NSInteger)delta completion:(nullable TTTwinklyCompletion)completion;
- (void)playEffect:(NSDictionary *)effect completion:(nullable TTTwinklyCompletion)completion;
- (void)fadeOutOverDuration:(NSInteger)seconds completion:(nullable TTTwinklyCompletion)completion;
- (void)cancelFade;

@end

NS_ASSUME_NONNULL_END
