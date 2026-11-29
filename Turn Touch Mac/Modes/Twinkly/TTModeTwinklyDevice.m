//
//  TTModeTwinklyDevice.m
//  Turn Touch Mac
//
//  Created by Samuel Clay on 11/28/26.
//  Copyright © 2026 Turn Touch. All rights reserved.
//

#import "TTModeTwinklyDevice.h"
#import "TTModeTwinkly.h"

NSString *const TTTwinklyErrorDomain = @"TTTwinkly";
NSString *const kTwinklyEffectId = @"id";
NSString *const kTwinklyEffectName = @"name";

static NSString *const kTwinklyMovieIdKey = @"movieId";
static NSInteger const kTwinklyResponseOK = 1000;
static NSInteger const kTwinklyFullBrightness = 100;
static NSInteger const kTwinklySleepFloor = 5;

@interface TTModeTwinklyDevice ()

@property (nonatomic, copy, nullable) NSString *authToken;
@property (nonatomic, strong, nullable) NSMutableArray<TTTwinklyCompletion> *pendingLogins;
@property (nonatomic, strong, nullable) NSTimer *fadeTimer;
@property (nonatomic) NSInteger fadeStartBrightness;
// Bumped by every command, so a Sleep still reading state can tell a newer command came first.
@property (nonatomic) NSUInteger fadeGeneration;
// Brightness to put back after an interrupted fade, or -1.
@property (nonatomic) NSInteger restoreBrightness;

@end

@implementation TTModeTwinklyDevice

- (instancetype)init {
    if (self = [super init]) {
        _identifier = @"";
        _ipAddress = @"";
        _name = @"Twinkly";
        _effects = @[];
        _brightness = -1;
        _restoreBrightness = -1;
    }
    return self;
}

- (NSString *)description {
    return [NSString stringWithFormat:@"<Twinkly %@ %@ (%@)>", self.name, self.ipAddress, self.identifier];
}

#pragma mark - Persistence

+ (NSString *)stringValue:(id)value {
    return [value isKindOfClass:[NSString class]] && [value length] ? value : nil;
}

+ (instancetype)deviceWithDictionary:(NSDictionary *)dictionary {
    if (![dictionary isKindOfClass:[NSDictionary class]]) return nil;
    NSString *identifier = [self stringValue:dictionary[@"id"]];
    NSString *ipAddress = [self stringValue:dictionary[@"ip"]];
    if (!identifier || !ipAddress) return nil;

    TTModeTwinklyDevice *device = [[self alloc] init];
    device.identifier = identifier;
    device.ipAddress = ipAddress;
    device.name = [self stringValue:dictionary[@"name"]] ?: @"Twinkly";
    device.productCode = [self stringValue:dictionary[@"product"]];
    device.ledCount = [dictionary[@"leds"] isKindOfClass:[NSNumber class]] ? [dictionary[@"leds"] integerValue] : 0;
    device.lastOnMode = [self stringValue:dictionary[@"lastOnMode"]];
    device.groupId = [self stringValue:dictionary[@"group"]];

    NSMutableArray *effects = [NSMutableArray array];
    if ([dictionary[@"effects"] isKindOfClass:[NSArray class]]) {
        for (NSDictionary *effect in dictionary[@"effects"]) {
            // Built-in effects store an empty name and are labeled when displayed.
            if ([effect isKindOfClass:[NSDictionary class]] &&
                [self stringValue:effect[kTwinklyEffectId]] &&
                [effect[kTwinklyEffectName] isKindOfClass:[NSString class]]) {
                [effects addObject:effect];
            }
        }
    }
    device.effects = effects;
    return device;
}

+ (instancetype)deviceWithGestalt:(NSDictionary *)gestalt ipAddress:(NSString *)ipAddress {
    if (![gestalt isKindOfClass:[NSDictionary class]] || !ipAddress.length) return nil;
    NSString *identifier = [[self stringValue:gestalt[@"mac"]] lowercaseString] ?: [self stringValue:gestalt[@"uuid"]];
    if (!identifier) return nil;

    TTModeTwinklyDevice *device = [[self alloc] init];
    device.identifier = identifier;
    device.ipAddress = ipAddress;
    device.name = [self stringValue:gestalt[@"device_name"]] ?: [self stringValue:gestalt[@"product_name"]] ?: @"Twinkly";
    device.productCode = [self stringValue:gestalt[@"product_code"]];
    device.ledCount = [gestalt[@"number_of_led"] isKindOfClass:[NSNumber class]] ? [gestalt[@"number_of_led"] integerValue] : 0;
    return device;
}

- (NSDictionary *)dictionary {
    NSMutableDictionary *dictionary = [NSMutableDictionary dictionary];
    dictionary[@"id"] = self.identifier;
    dictionary[@"ip"] = self.ipAddress;
    dictionary[@"name"] = self.name;
    dictionary[@"leds"] = @(self.ledCount);
    if (self.productCode) dictionary[@"product"] = self.productCode;
    if (self.lastOnMode) dictionary[@"lastOnMode"] = self.lastOnMode;
    if (self.groupId) dictionary[@"group"] = self.groupId;
    dictionary[@"effects"] = self.effects ?: @[];
    return dictionary;
}

- (NSString *)shortName {
    // "Twinkly Haight Left" reads as "Haight Left" inside a group name.
    if ([self.name.lowercaseString hasPrefix:@"twinkly "] && self.name.length > 8) return [self.name substringFromIndex:8];
    return self.name;
}

- (BOOL)isOn {
    return self.ledMode.length && ![self.ledMode isEqualToString:@"off"];
}

- (void)setReachable:(BOOL)reachable {
    _reachable = reachable;
    if (!reachable) self.stateKnown = NO;
}

#pragma mark - Effects

+ (NSString *)kindForEffectId:(NSString *)effectId {
    if ([effectId hasPrefix:@"effect:"]) return @"effect";
    if ([effectId isEqualToString:@"playlist"]) return @"playlist";
    return @"movie";
}

+ (NSInteger)effectIndexForEffectId:(NSString *)effectId {
    return [[effectId substringFromIndex:@"effect:".length] integerValue];
}

+ (NSArray<NSDictionary *> *)sortedEffects:(NSArray<NSDictionary *> *)effects {
    return [effects sortedArrayUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        NSArray *order = @[@"movie", @"playlist", @"effect"];
        NSString *aKind = [self kindForEffectId:a[kTwinklyEffectId]];
        NSString *bKind = [self kindForEffectId:b[kTwinklyEffectId]];
        NSUInteger aOrder = [order indexOfObject:aKind];
        NSUInteger bOrder = [order indexOfObject:bKind];
        if (aOrder != bOrder) return aOrder < bOrder ? NSOrderedAscending : NSOrderedDescending;
        if ([aKind isEqualToString:@"effect"]) {
            NSInteger aIndex = [self effectIndexForEffectId:a[kTwinklyEffectId]];
            NSInteger bIndex = [self effectIndexForEffectId:b[kTwinklyEffectId]];
            if (aIndex == bIndex) return NSOrderedSame;
            return aIndex < bIndex ? NSOrderedAscending : NSOrderedDescending;
        }
        return [a[kTwinklyEffectName] localizedCaseInsensitiveCompare:b[kTwinklyEffectName]];
    }];
}

#pragma mark - HTTP

+ (NSURLSession *)session {
    static NSURLSession *session;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSURLSessionConfiguration *config = [NSURLSessionConfiguration ephemeralSessionConfiguration];
        // A light can take a few seconds to answer the first request after it has been idle.
        config.timeoutIntervalForRequest = 8;
        config.timeoutIntervalForResource = 12;
        // One connection per light keeps its commands in order, e.g. a fade step can't
        // land after the brightness that an interrupted fade restores.
        config.HTTPMaximumConnectionsPerHost = 1;
        config.requestCachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
        session = [NSURLSession sessionWithConfiguration:config];
    });
    return session;
}

+ (NSError *)errorWithCode:(NSInteger)code message:(NSString *)message {
    return [NSError errorWithDomain:TTTwinklyErrorDomain code:code userInfo:@{NSLocalizedDescriptionKey: message}];
}

+ (NSURL *)URLForAddress:(NSString *)ipAddress path:(NSString *)path {
    return [NSURL URLWithString:[NSString stringWithFormat:@"http://%@/xled/v1/%@", ipAddress, path]];
}

// Performs one request. A JSON "code" other than 1000 is reported as an error.
+ (void)performRequest:(NSURL *)url
                method:(NSString *)method
                  body:(NSDictionary *)body
                 token:(NSString *)token
               timeout:(NSTimeInterval)timeout
            completion:(void (^)(NSDictionary *json, NSInteger status, NSError *error))completion {
    if (!url) {
        completion(nil, 0, [self errorWithCode:-1 message:@"Invalid address"]);
        return;
    }
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
    request.HTTPMethod = method;
    if (timeout > 0) request.timeoutInterval = timeout;
    if (body) {
        request.HTTPBody = [NSJSONSerialization dataWithJSONObject:body options:0 error:nil];
        [request setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    }
    if (token) [request setValue:token forHTTPHeaderField:@"X-Auth-Token"];

    NSURLSessionDataTask *task = [[self session] dataTaskWithRequest:request
                                                   completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        NSInteger status = [response isKindOfClass:[NSHTTPURLResponse class]] ? ((NSHTTPURLResponse *)response).statusCode : 0;
        NSDictionary *json = nil;
        if (data.length) {
            id object = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
            if ([object isKindOfClass:[NSDictionary class]]) json = object;
        }
        NSError *result = error;
        if (!result && (status < 200 || status >= 300)) {
            result = [self errorWithCode:status message:[NSString stringWithFormat:@"HTTP %ld", (long)status]];
        }
        if (!result && [json[@"code"] isKindOfClass:[NSNumber class]] && [json[@"code"] integerValue] != kTwinklyResponseOK) {
            result = [self errorWithCode:[json[@"code"] integerValue]
                                 message:[NSString stringWithFormat:@"Twinkly code %@", json[@"code"]]];
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            completion(json, status, result);
        });
    }];
    [task resume];
}

+ (void)fetchGestaltAtAddress:(NSString *)ipAddress
                      timeout:(NSTimeInterval)timeout
                   completion:(void (^)(NSDictionary *gestalt, NSError *error))completion {
    [self performRequest:[self URLForAddress:ipAddress path:@"gestalt"]
                  method:@"GET" body:nil token:nil timeout:timeout
              completion:^(NSDictionary *json, NSInteger status, NSError *error) {
        // Only answer for a Twinkly: its gestalt carries a hardware id and LED count.
        if (!error && !(json[@"hw_id"] && json[@"number_of_led"])) {
            error = [self errorWithCode:-2 message:@"Not a Twinkly"];
        }
        completion(error ? nil : json, error);
    }];
}

- (void)loginWithCompletion:(TTTwinklyCompletion)completion {
    if (self.pendingLogins) {
        [self.pendingLogins addObject:completion];
        return;
    }
    self.pendingLogins = [NSMutableArray arrayWithObject:completion];

    void (^finish)(NSError *) = ^(NSError *error) {
        NSArray<TTTwinklyCompletion> *waiting = self.pendingLogins;
        self.pendingLogins = nil;
        for (TTTwinklyCompletion waiter in waiting) waiter(error);
    };

    uint8_t bytes[32];
    arc4random_buf(bytes, sizeof(bytes));
    NSString *challenge = [[NSData dataWithBytes:bytes length:sizeof(bytes)] base64EncodedStringWithOptions:0];

    [TTModeTwinklyDevice performRequest:[TTModeTwinklyDevice URLForAddress:self.ipAddress path:@"login"]
                                 method:@"POST" body:@{@"challenge": challenge} token:nil timeout:0
                             completion:^(NSDictionary *json, NSInteger status, NSError *error) {
        NSString *token = [TTModeTwinklyDevice stringValue:json[@"authentication_token"]];
        if (error || !token) {
            finish(error ?: [TTModeTwinklyDevice errorWithCode:-3 message:@"Login failed"]);
            return;
        }
        NSString *response = [TTModeTwinklyDevice stringValue:json[@"challenge-response"]];
        [TTModeTwinklyDevice performRequest:[TTModeTwinklyDevice URLForAddress:self.ipAddress path:@"verify"]
                                     method:@"POST"
                                       body:response ? @{@"challenge-response": response} : @{}
                                      token:token timeout:0
                                 completion:^(NSDictionary *verifyJson, NSInteger verifyStatus, NSError *verifyError) {
            if (!verifyError) self.authToken = token;
            finish(verifyError);
        }];
    }];
}

- (void)request:(NSString *)path
         method:(NSString *)method
           body:(NSDictionary *)body
     completion:(void (^)(NSDictionary *json, NSError *error))completion {
    [self request:path method:method body:body retry:YES completion:completion];
}

- (void)request:(NSString *)path
         method:(NSString *)method
           body:(NSDictionary *)body
          retry:(BOOL)retry
     completion:(void (^)(NSDictionary *json, NSError *error))completion {
    void (^send)(void) = ^{
        NSString *token = self.authToken;
        [TTModeTwinklyDevice performRequest:[TTModeTwinklyDevice URLForAddress:self.ipAddress path:path]
                                     method:method body:body token:token timeout:0
                                 completion:^(NSDictionary *json, NSInteger status, NSError *error) {
            if (status == 401 && retry) {
                // Another app logged in, which invalidates our token. Log in again once.
                if ([self.authToken isEqualToString:token]) self.authToken = nil;
                [self request:path method:method body:body retry:NO completion:completion];
                return;
            }
            [self noteResult:error];
            if (completion) completion(json, error);
        }];
    };

    if (self.authToken) {
        send();
        return;
    }
    [self loginWithCompletion:^(NSError *error) {
        if (error) {
            [self noteResult:error];
            if (completion) completion(nil, error);
            return;
        }
        send();
    }];
}

- (void)noteResult:(NSError *)error {
    BOOL reachable = !error || ![error.domain isEqualToString:NSURLErrorDomain];
    if (reachable != self.reachable || !self.checked) {
        self.checked = YES;
        self.reachable = reachable;
        [TTModeTwinkly deviceDidChange:self];
    }
    if (!reachable) {
        [TTModeTwinkly deviceBecameUnreachable:self];
    }
}

#pragma mark - State

- (void)refreshStateWithCompletion:(TTTwinklyCompletion)completion {
    [self request:@"led/mode" method:@"GET" body:nil completion:^(NSDictionary *json, NSError *error) {
        if (error) {
            self.stateKnown = NO;
            [TTModeTwinkly deviceDidChange:self];
            if (completion) completion(error);
            return;
        }
        self.ledMode = [TTModeTwinklyDevice stringValue:json[@"mode"]];
        self.currentEffectName = [self effectNameForModeResponse:json];
        self.currentEffectId = [self effectIdForModeResponse:json];

        [self request:@"led/out/brightness" method:@"GET" body:nil completion:^(NSDictionary *brightnessJson, NSError *brightnessError) {
            if (!brightnessError) {
                // "disabled" means no dimming filter, so the light runs at full brightness.
                BOOL dimmed = ![brightnessJson[@"mode"] isEqual:@"disabled"];
                self.brightness = dimmed ? [brightnessJson[@"value"] integerValue] : kTwinklyFullBrightness;
            }
            self.stateKnown = !brightnessError;

            if ([self.ledMode isEqualToString:@"effect"]) {
                [self request:@"led/effects/current" method:@"GET" body:nil completion:^(NSDictionary *effectJson, NSError *effectError) {
                    NSNumber *index = effectJson[@"preset_id"] ?: effectJson[@"effect_id"];
                    if (!effectError && [index isKindOfClass:[NSNumber class]]) {
                        self.currentEffectId = [NSString stringWithFormat:@"effect:%@", index];
                        self.currentEffectName = [TTModeTwinklyDevice displayNameForEffect:@{
                            kTwinklyEffectId: [NSString stringWithFormat:@"effect:%@", index],
                            kTwinklyEffectName: @""}];
                    }
                    [TTModeTwinkly deviceDidChange:self];
                    if (completion) completion(brightnessError);
                }];
                return;
            }
            [TTModeTwinkly deviceDidChange:self];
            if (completion) completion(brightnessError);
        }];
    }];
}

- (NSString *)effectNameForModeResponse:(NSDictionary *)json {
    NSString *mode = json[@"mode"];
    if ([mode isEqualToString:@"movie"]) {
        NSString *uniqueId = [TTModeTwinklyDevice stringValue:json[@"unique_id"]];
        for (NSDictionary *effect in self.effects) {
            if (uniqueId && [effect[kTwinklyEffectId] isEqualToString:[@"movie:" stringByAppendingString:uniqueId]]) {
                return effect[kTwinklyEffectName];
            }
        }
        return [TTModeTwinklyDevice stringValue:json[@"name"]];
    }
    if ([mode isEqualToString:@"playlist"]) {
        return [TTModeTwinklyDevice stringValue:json[@"name"]] ?: TTText(@"Playlist");
    }
    if ([mode isEqualToString:@"color"]) {
        return TTText(@"Solid color");
    }
    if ([mode isEqualToString:@"effect"]) {
        return TTText(@"Built-in effect");
    }
    return nil;
}

- (NSString *)effectIdForModeResponse:(NSDictionary *)json {
    NSString *mode = json[@"mode"];
    if ([mode isEqualToString:@"movie"]) {
        NSString *uniqueId = [TTModeTwinklyDevice stringValue:json[@"unique_id"]];
        if (uniqueId) return [@"movie:" stringByAppendingString:uniqueId];
        return [json[@"id"] isKindOfClass:[NSNumber class]] ? [NSString stringWithFormat:@"movie-id:%@", json[@"id"]] : @"movie";
    }
    if ([mode isEqualToString:@"playlist"]) return @"playlist";
    return nil;  // Built-in effects are read from led/effects/current.
}

- (void)fetchDetailsWithCompletion:(TTTwinklyCompletion)completion {
    [self request:@"summary" method:@"GET" body:nil completion:^(NSDictionary *json, NSError *error) {
        if ([error.domain isEqualToString:NSURLErrorDomain]) {
            if (completion) completion(error);
            return;
        }
        if (!error) {
            // Lights synced in the Twinkly app share a group uid; one leads, the rest follow.
            NSDictionary *group = [json[@"group"] isKindOfClass:[NSDictionary class]] ? json[@"group"] : nil;
            NSString *uid = [TTModeTwinklyDevice stringValue:group[@"uid"]];
            BOOL grouped = [@[@"master", @"slave"] containsObject:group[@"mode"] ?: @""] && uid;
            NSString *groupId = grouped ? [@"twinkly:" stringByAppendingString:uid] : nil;
            if (groupId != self.groupId && ![groupId isEqualToString:self.groupId]) {
                self.groupId = groupId;
                [TTModeTwinkly storeDevices];
                [TTModeTwinkly deviceDidChange:self];
            }
        }
        [self fetchEffectsWithCompletion:completion];
    }];
}

+ (NSString *)displayNameForEffect:(NSDictionary *)effect {
    NSString *effectId = effect[kTwinklyEffectId];
    if ([effectId hasPrefix:@"effect:"]) {
        return [NSString stringWithFormat:TTText(@"Built-in effect %@"),
                @([self effectIndexForEffectId:effectId] + 1)];
    }
    if ([effectId isEqualToString:@"playlist"] && ![self stringValue:effect[kTwinklyEffectName]]) {
        return TTText(@"Playlist");
    }
    return [self stringValue:effect[kTwinklyEffectName]] ?: TTText(@"Saved effect");
}

- (void)fetchEffectsWithCompletion:(TTTwinklyCompletion)completion {
    NSMutableArray<NSDictionary *> *effects = [NSMutableArray array];

    [self request:@"movies" method:@"GET" body:nil completion:^(NSDictionary *json, NSError *error) {
        // Firmware before 2.5.6 has no movie list (404). Any other failure keeps the saved effects.
        BOOL noMovieList = [error.domain isEqualToString:TTTwinklyErrorDomain] && error.code == 404;
        if (error && !noMovieList) {
            if (completion) completion(error);
            return;
        }
        if (!error && [json[@"movies"] isKindOfClass:[NSArray class]]) {
            for (NSDictionary *movie in json[@"movies"]) {
                if (![movie isKindOfClass:[NSDictionary class]]) continue;
                NSNumber *movieId = movie[@"id"];
                if (![movieId isKindOfClass:[NSNumber class]]) continue;
                NSString *uniqueId = [TTModeTwinklyDevice stringValue:movie[@"unique_id"]];
                NSString *name = [TTModeTwinklyDevice stringValue:movie[@"name"]] ?:
                    [NSString stringWithFormat:TTText(@"Saved effect %@"), @(movieId.integerValue + 1)];
                [effects addObject:@{kTwinklyEffectId: uniqueId ? [@"movie:" stringByAppendingString:uniqueId] :
                                                                  [NSString stringWithFormat:@"movie-id:%@", movieId],
                                     kTwinklyEffectName: name,
                                     kTwinklyMovieIdKey: movieId}];
            }
        } else if (noMovieList) {
            // That firmware plays its single saved movie in movie mode.
            [effects addObject:@{kTwinklyEffectId: @"movie", kTwinklyEffectName: TTText(@"Saved effect")}];
        }

        [self request:@"playlist" method:@"GET" body:nil completion:^(NSDictionary *playlistJson, NSError *playlistError) {
            if ([playlistError.domain isEqualToString:NSURLErrorDomain]) {
                if (completion) completion(playlistError);
                return;
            }
            NSArray *entries = playlistJson[@"entries"];
            if (!playlistError && [entries isKindOfClass:[NSArray class]] && entries.count > 0) {
                NSString *name = [TTModeTwinklyDevice stringValue:playlistJson[@"name"]];
                [effects addObject:@{kTwinklyEffectId: @"playlist", kTwinklyEffectName: name ?: @""}];
            }

            [self request:@"led/effects" method:@"GET" body:nil completion:^(NSDictionary *effectsJson, NSError *effectsError) {
                if ([effectsError.domain isEqualToString:NSURLErrorDomain]) {
                    if (completion) completion(effectsError);
                    return;
                }
                NSInteger count = effectsError ? 0 : [effectsJson[@"effects_number"] integerValue];
                for (NSInteger index = 0; index < count; index++) {
                    [effects addObject:@{kTwinklyEffectId: [NSString stringWithFormat:@"effect:%ld", (long)index],
                                         kTwinklyEffectName: @""}];
                }
                self.effects = [TTModeTwinklyDevice sortedEffects:effects];
                [TTModeTwinkly storeDevices];
                [TTModeTwinkly deviceDidChange:self];
                if (completion) completion(nil);
            }];
        }];
    }];
}

#pragma mark - Commands

- (void)postMode:(NSString *)mode completion:(TTTwinklyCompletion)completion {
    [self request:@"led/mode" method:@"POST" body:@{@"mode": mode} completion:^(NSDictionary *json, NSError *error) {
        if (!error) {
            self.ledMode = mode;
            [TTModeTwinkly deviceDidChange:self];
        }
        if (completion) completion(error);
    }];
}

- (void)postBrightness:(NSInteger)value completion:(TTTwinklyCompletion)completion {
    NSInteger clamped = MAX(0, MIN(kTwinklyFullBrightness, value));
    [self request:@"led/out/brightness" method:@"POST"
             body:@{@"mode": @"enabled", @"type": @"A", @"value": @(clamped)}
       completion:^(NSDictionary *json, NSError *error) {
        if (!error) self.brightness = clamped;
        if (completion) completion(error);
    }];
}

- (void)rememberOnMode {
    NSString *mode = self.ledMode;
    // Realtime mode belongs to whichever app is streaming frames, so it is not restored.
    if (![@[@"movie", @"effect", @"playlist", @"color", @"demo"] containsObject:mode ?: @""]) return;
    if ([mode isEqualToString:self.lastOnMode]) return;
    self.lastOnMode = mode;
    [TTModeTwinkly storeDevices];
}

// Twinkly turns a light on whenever its brightness (or effect) is written, so
// nothing is written to a light that is off unless it is being turned on.
// A brightness left behind by Sleep is therefore restored as the light turns on.
- (NSInteger)takeBrightnessToRestore {
    NSInteger restore = self.restoreBrightness;
    [self setPendingBrightness:-1];
    if (restore < 0 && self.stateKnown && self.brightness == 0) {
        restore = kTwinklyFullBrightness;
    }
    return restore;
}

- (void)setPendingBrightness:(NSInteger)brightness {
    self.restoreBrightness = brightness;
}

// Turns off the brightness filter, so the light next comes on at full brightness from
// any app. Unlike writing a brightness value, this does not turn an off light on.
- (void)postFullBrightness:(TTTwinklyCompletion)completion {
    [self request:@"led/out/brightness" method:@"POST" body:@{@"mode": @"disabled"}
       completion:^(NSDictionary *json, NSError *error) {
        if (!error) self.brightness = kTwinklyFullBrightness;
        if (completion) completion(error);
    }];
}

// After Sleep the light comes back at full brightness, however it is next turned on.
- (void)turnOffForSleep:(TTTwinklyCompletion)completion {
    [self rememberOnMode];
    [self postMode:@"off" completion:^(NSError *error) {
        if (error) {
            if (completion) completion(error);
            return;
        }
        [self postFullBrightness:completion];
    }];
}

- (void)restoreBrightnessIfNeeded:(NSInteger)brightness then:(TTTwinklyCompletion)next {
    if (brightness < 0) {
        next(nil);
        return;
    }
    [self postBrightness:brightness completion:next];
}

- (void)postOnMode:(TTTwinklyCompletion)completion {
    NSString *mode = self.lastOnMode ?: @"movie";
    [self postMode:mode completion:^(NSError *error) {
        if (error && ![error.domain isEqualToString:NSURLErrorDomain] && ![mode isEqualToString:@"effect"]) {
            // Movie and playlist modes fail when nothing is saved on the light,
            // but built-in effects are always available.
            [self postMode:@"effect" completion:completion];
            return;
        }
        if (completion) completion(error);
    }];
}

- (void)turnOnWithCompletion:(TTTwinklyCompletion)completion {
    [self cancelFade];
    NSInteger restore = [self takeBrightnessToRestore];
    [self restoreBrightnessIfNeeded:restore then:^(NSError *brightnessError) {
        [self postOnMode:completion];
    }];
}

- (void)turnOffWithCompletion:(TTTwinklyCompletion)completion {
    [self cancelFade];
    if (self.restoreBrightness >= 0) {
        // Turning off during Sleep finishes it.
        [self setPendingBrightness:-1];
        [self turnOffForSleep:completion];
        return;
    }
    [self rememberOnMode];
    [self postMode:@"off" completion:completion];
}

- (void)adjustBrightnessBy:(NSInteger)delta completion:(TTTwinklyCompletion)completion {
    [self cancelFade];

    [self refreshStateWithCompletion:^(NSError *error) {
        if (error) {
            if (completion) completion(error);
            return;
        }
        NSInteger current = MAX(0, self.brightness);
        NSInteger target = MAX(0, MIN(kTwinklyFullBrightness, current + delta));
        BOOL on = [self isOn];
        [self setPendingBrightness:-1];

        if (!on && delta < 0) {
            // Writing a brightness would turn the light on.
            if (completion) completion(nil);
        } else if (!on) {
            // The brightness write turns the light on; then restore its effect.
            [self postBrightness:MAX(target, kTwinklyBrightnessStep) completion:^(NSError *brightnessError) {
                if (brightnessError) {
                    if (completion) completion(brightnessError);
                    return;
                }
                [self postOnMode:completion];
            }];
        } else if (target == 0) {
            // Dimming past the lowest step turns the light off at that step,
            // so it comes back visible.
            [self turnOffWithCompletion:completion];
        } else {
            [self postBrightness:target completion:completion];
        }
    }];
}

- (void)findMovieIdForEffect:(NSDictionary *)effect
                  refetching:(BOOL)refetch
                  completion:(void (^)(NSNumber *movieId, NSError *error))completion {
    NSString *effectId = effect[kTwinklyEffectId];
    for (NSDictionary *candidate in self.effects) {
        if ([candidate[kTwinklyEffectId] isEqualToString:effectId] && candidate[kTwinklyMovieIdKey]) {
            completion(candidate[kTwinklyMovieIdKey], nil);
            return;
        }
    }
    // The light may have been given the same effect under a different id.
    NSString *name = effect[kTwinklyEffectName];
    for (NSDictionary *candidate in self.effects) {
        if (name.length && [candidate[kTwinklyEffectName] isEqualToString:name] && candidate[kTwinklyMovieIdKey]) {
            completion(candidate[kTwinklyMovieIdKey], nil);
            return;
        }
    }
    if (!refetch) {
        completion(nil, [TTModeTwinklyDevice errorWithCode:-4 message:@"Effect is not saved on this light"]);
        return;
    }
    [self fetchEffectsWithCompletion:^(NSError *error) {
        if (error) {
            completion(nil, error);
            return;
        }
        [self findMovieIdForEffect:effect refetching:NO completion:completion];
    }];
}

// Confirms this light has the effect before anything is written, because any
// write turns an off light on. Movies resolve to the light's own movie id.
- (void)resolveEffect:(NSDictionary *)effect
           refetching:(BOOL)refetch
           completion:(void (^)(NSNumber *movieId, NSError *error))completion {
    NSString *effectId = effect[kTwinklyEffectId];
    if ([effectId isEqualToString:@"movie"]) {
        completion(nil, nil);
        return;
    }
    if ([[TTModeTwinklyDevice kindForEffectId:effectId] isEqualToString:@"movie"]) {
        [self findMovieIdForEffect:effect refetching:refetch completion:completion];
        return;
    }
    if (!self.effects.count || [[self.effects valueForKey:kTwinklyEffectId] containsObject:effectId]) {
        completion(nil, nil);
        return;
    }
    if (!refetch) {
        completion(nil, [TTModeTwinklyDevice errorWithCode:-4 message:@"Effect is not available on this light"]);
        return;
    }
    [self fetchEffectsWithCompletion:^(NSError *error) {
        if (error) {
            completion(nil, error);
            return;
        }
        [self resolveEffect:effect refetching:NO completion:completion];
    }];
}

- (void)playEffect:(NSDictionary *)effect completion:(TTTwinklyCompletion)completion {
    NSString *effectId = effect[kTwinklyEffectId];
    NSString *kind = [TTModeTwinklyDevice kindForEffectId:effectId];

    TTTwinklyCompletion finish = ^(NSError *error) {
        if (!error) {
            self.currentEffectName = [TTModeTwinklyDevice displayNameForEffect:effect];
            self.currentEffectId = effectId;
            [self rememberOnMode];
            [TTModeTwinkly deviceDidChange:self];
        }
        if (completion) completion(error);
    };

    [self resolveEffect:effect refetching:YES completion:^(NSNumber *movieId, NSError *resolveError) {
        if (resolveError) {
            finish(resolveError);
            return;
        }
        [self cancelFade];
        NSInteger restore = [self takeBrightnessToRestore];
        [self restoreBrightnessIfNeeded:restore then:^(NSError *brightnessError) {
            if ([kind isEqualToString:@"playlist"]) {
                [self postMode:@"playlist" completion:finish];
            } else if ([kind isEqualToString:@"effect"]) {
                NSInteger index = [TTModeTwinklyDevice effectIndexForEffectId:effectId];
                [self request:@"led/effects/current" method:@"POST" body:@{@"effect_id": @(index)}
                   completion:^(NSDictionary *json, NSError *error) {
                    if (error) {
                        finish(error);
                        return;
                    }
                    [self postMode:@"effect" completion:finish];
                }];
            } else if (!movieId) {
                [self postMode:@"movie" completion:finish];
            } else {
                [self request:@"movies/current" method:@"POST" body:@{@"id": movieId}
                   completion:^(NSDictionary *json, NSError *movieError) {
                    if (movieError) {
                        finish(movieError);
                        return;
                    }
                    [self postMode:@"movie" completion:finish];
                }];
            }
        }];
    }];
}

#pragma mark - Sleep

- (void)fadeOutOverDuration:(NSInteger)seconds completion:(TTTwinklyCompletion)completion {
    // Sleeping again mid-fade keeps the brightness from before the first Sleep.
    NSInteger original = self.fadeTimer ? self.fadeStartBrightness : -1;
    if (self.fadeTimer) {
        [self.fadeTimer invalidate];
        self.fadeTimer = nil;
    }
    NSUInteger generation = ++self.fadeGeneration;

    [self refreshStateWithCompletion:^(NSError *error) {
        if (generation != self.fadeGeneration) {
            // Another command (or another Sleep) arrived while reading the light's state.
            if (completion) completion(nil);
            return;
        }
        if (error) {
            if (completion) completion(error);
            return;
        }
        if (![self isOn]) {
            if (completion) completion(nil);
            return;
        }
        NSInteger start = self.brightness > 0 ? self.brightness : kTwinklyFullBrightness;
        NSInteger restoreTarget = original >= 0 ? original : start;
        if (seconds <= 0 || start <= kTwinklySleepFloor) {
            [self turnOffForSleep:completion];
            return;
        }

        // Twinkly has no transition time, so step the brightness down ourselves,
        // to a floor that stays visible if the light is next turned on elsewhere.
        NSInteger range = start - kTwinklySleepFloor;
        NSTimeInterval interval = MAX(0.25, (double)seconds / (double)range);
        NSInteger steps = MAX(1, (NSInteger)llround(seconds / interval));
        __block NSInteger step = 0;
        __weak typeof(self) weakSelf = self;
        self.fadeStartBrightness = restoreTarget;
        self.fadeTimer = [NSTimer scheduledTimerWithTimeInterval:interval repeats:YES block:^(NSTimer *timer) {
            TTModeTwinklyDevice *device = weakSelf;
            if (!device) {
                [timer invalidate];
                return;
            }
            step++;
            if (step >= steps) {
                [timer invalidate];
                device.fadeTimer = nil;
                [device turnOffForSleep:completion];
                return;
            }
            NSInteger value = (NSInteger)llround(start - range * ((double)step / (double)steps));
            [device postBrightness:MAX(kTwinklySleepFloor, value) completion:nil];
        }];
    }];
}

- (void)cancelFade {
    self.fadeGeneration++;
    if (!self.fadeTimer) return;
    [self.fadeTimer invalidate];
    self.fadeTimer = nil;
    [self setPendingBrightness:self.fadeStartBrightness];
}

@end
