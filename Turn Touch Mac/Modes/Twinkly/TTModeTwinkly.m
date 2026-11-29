//
//  TTModeTwinkly.m
//  Turn Touch Mac
//
//  Created by Samuel Clay on 11/28/26.
//  Copyright © 2026 Turn Touch. All rights reserved.
//

#import "TTModeTwinkly.h"
#import "TTModeTwinklyDiscovery.h"

NSString *const TTModeTwinklyDidChangeNotification = @"TTModeTwinklyDidChangeNotification";

NSString *const kTwinklySelectedDevices = @"twinklyDevices";
NSString *const kTwinklyEffect = @"twinklyEffect";
NSString *const kTwinklyEffectTitle = @"twinklyEffectTitle";
NSString *const kTwinklyDoubleTapEffect = @"doubleTapTwinklyEffect";
NSString *const kTwinklyDoubleTapEffectTitle = @"doubleTapTwinklyEffectTitle";
NSString *const kTwinklyDuration = @"twinklyDuration";
NSString *const kTwinklyDoubleTapDuration = @"twinklyDoubleTapDuration";

NSInteger const kTwinklyBrightnessStep = 10;

static NSString *const kTwinklySavedDevices = @"TT:twinkly:devices";
static NSString *const kTwinklySavedGroups = @"TT:twinkly:groups";
static NSString *const kTwinklyGroupNames = @"TT:twinkly:groupNames";
static NSTimeInterval const kTwinklyRediscoveryInterval = 60;
static NSTimeInterval const kTwinklyRefreshInterval = 10;

static TTTwinklyState twinklyState = TWINKLY_STATE_NOT_CONNECTED;
static NSMutableArray<TTModeTwinklyDevice *> *twinklyDevices;
static NSString *lastSearchMessage;
static NSDate *lastRediscovery;
static NSDate *lastRefresh;
static BOOL notificationPending;

@implementation TTModeTwinkly

+ (void)initialize {
    if (self != [TTModeTwinkly class]) return;
    twinklyDevices = [NSMutableArray array];
    for (NSDictionary *dictionary in [[NSUserDefaults standardUserDefaults] arrayForKey:kTwinklySavedDevices]) {
        TTModeTwinklyDevice *device = [TTModeTwinklyDevice deviceWithDictionary:dictionary];
        if (device) [twinklyDevices addObject:device];
    }
    twinklyState = twinklyDevices.count ? TWINKLY_STATE_CONNECTED : TWINKLY_STATE_NOT_CONNECTED;
}

#pragma mark - Shared state

+ (TTTwinklyState)twinklyState {
    return twinklyState;
}

+ (NSArray<TTModeTwinklyDevice *> *)devices {
    return [twinklyDevices copy];
}

+ (NSString *)lastSearchMessage {
    return lastSearchMessage;
}

+ (void)notifyChanged {
    // Coalesce bursts of updates (several lights answering at once) into one redraw.
    if (notificationPending) return;
    notificationPending = YES;
    dispatch_async(dispatch_get_main_queue(), ^{
        notificationPending = NO;
        [[NSNotificationCenter defaultCenter] postNotificationName:TTModeTwinklyDidChangeNotification object:nil];
    });
}

+ (void)deviceDidChange:(TTModeTwinklyDevice *)device {
    [self notifyChanged];
}

+ (void)storeDevices {
    NSMutableArray *dictionaries = [NSMutableArray array];
    for (TTModeTwinklyDevice *device in twinklyDevices) {
        [dictionaries addObject:[device dictionary]];
    }
    [[NSUserDefaults standardUserDefaults] setObject:dictionaries forKey:kTwinklySavedDevices];
}

+ (void)mergeDevices:(NSArray<TTModeTwinklyDevice *> *)found {
    [self mergeDevices:found addingNew:YES];
}

+ (void)mergeDevices:(NSArray<TTModeTwinklyDevice *> *)found addingNew:(BOOL)addNew {
    for (TTModeTwinklyDevice *device in found) {
        TTModeTwinklyDevice *existing = nil;
        for (TTModeTwinklyDevice *saved in twinklyDevices) {
            if ([saved.identifier isEqualToString:device.identifier]) {
                existing = saved;
                break;
            }
        }
        if (existing) {
            if (![existing.ipAddress isEqualToString:device.ipAddress]) {
                NSLog(@" ---> Twinkly %@ moved from %@ to %@", existing.name, existing.ipAddress, device.ipAddress);
            }
            existing.ipAddress = device.ipAddress;
            existing.name = device.name;
            existing.productCode = device.productCode;
            existing.ledCount = device.ledCount;
        } else if (addNew) {
            NSLog(@" ---> Twinkly found %@", device);
            [twinklyDevices addObject:device];
        }
    }
    [twinklyDevices sortUsingComparator:^NSComparisonResult(TTModeTwinklyDevice *a, TTModeTwinklyDevice *b) {
        return [a.name localizedStandardCompare:b.name];
    }];
}

+ (void)searchForDevices {
    if (twinklyState == TWINKLY_STATE_SEARCHING) return;
    twinklyState = TWINKLY_STATE_SEARCHING;
    lastSearchMessage = nil;
    [self notifyChanged];

    NSArray *known = [twinklyDevices valueForKey:@"ipAddress"];
    [TTModeTwinklyDiscovery discoverWithKnownAddresses:known completion:^(NSArray<TTModeTwinklyDevice *> *found) {
        NSLog(@" ---> Twinkly search found %lu light(s)", (unsigned long)found.count);
        lastRediscovery = [NSDate date];
        [self mergeDevices:found];
        [self storeDevices];
        twinklyState = twinklyDevices.count ? TWINKLY_STATE_CONNECTED : TWINKLY_STATE_NOT_CONNECTED;
        if (!found.count) {
            lastSearchMessage = TTText(@"No Twinkly lights found");
        }
        [self notifyChanged];
        lastRefresh = nil;
        [self refreshDevices];
    }];
}

+ (void)refreshDevices {
    // Batch actions create and activate a mode for every press; don't refresh each time.
    if (lastRefresh && -[lastRefresh timeIntervalSinceNow] < kTwinklyRefreshInterval) return;
    lastRefresh = [NSDate date];
    for (TTModeTwinklyDevice *device in twinklyDevices) {
        [device refreshStateWithCompletion:^(NSError *error) {
            if (error) return;
            [device fetchDetailsWithCompletion:nil];
        }];
    }
}

+ (void)deviceBecameUnreachable:(TTModeTwinklyDevice *)device {
    // The router may have given the light a new address. Look again, but not too often.
    if (twinklyState == TWINKLY_STATE_SEARCHING) return;
    if (lastRediscovery && -[lastRediscovery timeIntervalSinceNow] < kTwinklyRediscoveryInterval) return;
    lastRediscovery = [NSDate date];
    NSLog(@" ---> Twinkly %@ is not responding, looking for it on the network", device);
    [TTModeTwinklyDiscovery discoverWithKnownAddresses:@[] completion:^(NSArray<TTModeTwinklyDevice *> *found) {
        // Only follow saved lights to new addresses; adding lights is up to the person searching.
        [self mergeDevices:found addingNew:NO];
        [self storeDevices];
        [self notifyChanged];
    }];
}

+ (void)forgetDevice:(TTModeTwinklyDevice *)device {
    [device cancelFade];
    [twinklyDevices removeObject:device];
    [self storeDevices];
    if (twinklyState == TWINKLY_STATE_CONNECTED && !twinklyDevices.count) {
        twinklyState = TWINKLY_STATE_NOT_CONNECTED;
    }
    [self notifyChanged];
}

+ (NSArray<TTModeTwinklyDevice *> *)devicesForSelection:(id)selection {
    if (![selection isKindOfClass:[NSArray class]]) return [twinklyDevices copy];
    NSArray *devices = [self devicesMatchingSelection:selection];
    return devices.count ? devices : [twinklyDevices copy];
}

+ (NSArray<TTModeTwinklyDevice *> *)devicesMatchingSelection:(NSArray *)selection {
    NSMutableSet *identifiers = [NSMutableSet setWithArray:selection];
    for (NSDictionary *group in [self groups]) {
        if ([selection containsObject:group[@"id"]]) [identifiers addObjectsFromArray:group[@"lights"]];
    }
    NSMutableArray *devices = [NSMutableArray array];
    for (TTModeTwinklyDevice *device in twinklyDevices) {
        if ([identifiers containsObject:device.identifier]) [devices addObject:device];
    }
    return devices;
}

#pragma mark - Groups

+ (NSArray<NSDictionary *> *)groups {
    NSMutableArray<NSDictionary *> *groups = [NSMutableArray array];
    NSDictionary *names = [[NSUserDefaults standardUserDefaults] dictionaryForKey:kTwinklyGroupNames];

    // Twinkly sync groups, read from the lights. A group needs two saved members.
    NSMutableOrderedSet<NSString *> *groupIds = [NSMutableOrderedSet orderedSet];
    for (TTModeTwinklyDevice *device in twinklyDevices) {
        if (device.groupId) [groupIds addObject:device.groupId];
    }
    for (NSString *groupId in groupIds) {
        NSMutableArray *members = [NSMutableArray array];
        for (TTModeTwinklyDevice *device in twinklyDevices) {
            if ([device.groupId isEqualToString:groupId]) [members addObject:device];
        }
        if (members.count < 2) continue;
        NSString *name = [names[groupId] isKindOfClass:[NSString class]] && [names[groupId] length] ? names[groupId] :
            [[members valueForKey:@"shortName"] componentsJoinedByString:@" + "];
        [groups addObject:@{@"id": groupId, @"name": name, @"lights": [members valueForKey:@"identifier"]}];
    }

    for (NSDictionary *group in [[NSUserDefaults standardUserDefaults] arrayForKey:kTwinklySavedGroups]) {
        if (![group isKindOfClass:[NSDictionary class]] || ![group[@"id"] isKindOfClass:[NSString class]]) continue;
        NSString *name = [group[@"name"] isKindOfClass:[NSString class]] ? group[@"name"] : @"";
        NSArray *lights = [group[@"lights"] isKindOfClass:[NSArray class]] ? group[@"lights"] : @[];
        [groups addObject:@{@"id": group[@"id"], @"name": name, @"lights": lights}];
    }
    return groups;
}

+ (NSArray<TTModeTwinklyDevice *> *)devicesInGroup:(NSDictionary *)group {
    NSMutableArray *devices = [NSMutableArray array];
    for (TTModeTwinklyDevice *device in twinklyDevices) {
        if ([group[@"lights"] containsObject:device.identifier]) [devices addObject:device];
    }
    return devices;
}

+ (BOOL)isCustomGroup:(NSDictionary *)group {
    return [group[@"id"] hasPrefix:@"group:"];
}

+ (void)saveGroupNamed:(NSString *)name lights:(NSArray<NSString *> *)lightIds groupId:(NSString *)groupId {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    if ([groupId hasPrefix:@"twinkly:"]) {
        // Twinkly keeps group names in its app, so the name is stored here.
        NSMutableDictionary *names = [([defaults dictionaryForKey:kTwinklyGroupNames] ?: @{}) mutableCopy];
        if (name.length) names[groupId] = name; else [names removeObjectForKey:groupId];
        [defaults setObject:names forKey:kTwinklyGroupNames];
    } else {
        NSMutableArray *groups = [([defaults arrayForKey:kTwinklySavedGroups] ?: @[]) mutableCopy];
        NSDictionary *group = @{@"id": groupId ?: [@"group:" stringByAppendingString:[NSUUID UUID].UUIDString],
                                @"name": name ?: @"", @"lights": lightIds ?: @[]};
        NSUInteger index = [groups indexOfObjectPassingTest:^BOOL(NSDictionary *saved, NSUInteger i, BOOL *stop) {
            return [saved isKindOfClass:[NSDictionary class]] && [saved[@"id"] isEqual:group[@"id"]];
        }];
        if (index == NSNotFound) [groups addObject:group]; else groups[index] = group;
        [defaults setObject:groups forKey:kTwinklySavedGroups];
    }
    [self notifyChanged];
}

+ (void)deleteGroup:(NSDictionary *)group {
    if (![self isCustomGroup:group]) return;
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSMutableArray *groups = [([defaults arrayForKey:kTwinklySavedGroups] ?: @[]) mutableCopy];
    [groups filterUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSDictionary *saved, NSDictionary *bindings) {
        return ![saved isKindOfClass:[NSDictionary class]] || ![saved[@"id"] isEqual:group[@"id"]];
    }]];
    [defaults setObject:groups forKey:kTwinklySavedGroups];
    [self notifyChanged];
}

+ (NSArray<NSDictionary *> *)effectsForDevices:(NSArray<TTModeTwinklyDevice *> *)devices {
    NSMutableArray *effects = [NSMutableArray array];
    NSMutableSet *seen = [NSMutableSet set];
    for (TTModeTwinklyDevice *device in devices) {
        for (NSDictionary *effect in device.effects) {
            NSString *effectId = effect[kTwinklyEffectId];
            if ([seen containsObject:effectId]) continue;
            [seen addObject:effectId];
            [effects addObject:@{kTwinklyEffectId: effectId,
                                 kTwinklyEffectName: [TTModeTwinklyDevice displayNameForEffect:effect]}];
        }
    }
    return [TTModeTwinklyDevice sortedEffects:effects];
}

#pragma mark - Mode

+ (NSString *)title {
    return TTText(@"Twinkly");
}

+ (NSString *)description {
    return TTText(@"String lights and effects");
}

+ (NSString *)imageName {
    return @"mode_twinkly.png";
}

- (void)activate {
    if (!twinklyDevices.count) {
        [TTModeTwinkly searchForDevices];
    } else {
        [TTModeTwinkly refreshDevices];
    }
}

- (void)deactivate {
    // Fades keep running so Sleep still finishes after switching apps.
}

#pragma mark - Actions

- (NSArray *)actions {
    return @[@"TTModeTwinklyToggle",
             @"TTModeTwinklyTurnOn",
             @"TTModeTwinklyTurnOff",
             @"TTModeTwinklyEffect",
             @"TTModeTwinklyNextEffect",
             @"TTModeTwinklyRaiseBrightness",
             @"TTModeTwinklyLowerBrightness",
             @"TTModeTwinklySleep"];
}

- (BOOL)needsConnection {
    return twinklyDevices.count == 0;
}

- (BOOL)shouldUseModeOptionsForTTModeTwinklyToggle { return [self needsConnection]; }
- (BOOL)shouldUseModeOptionsForTTModeTwinklyTurnOn { return [self needsConnection]; }
- (BOOL)shouldUseModeOptionsForTTModeTwinklyTurnOff { return [self needsConnection]; }
- (BOOL)shouldUseModeOptionsForTTModeTwinklyEffect { return [self needsConnection]; }
- (BOOL)shouldUseModeOptionsForTTModeTwinklyNextEffect { return [self needsConnection]; }
- (BOOL)shouldUseModeOptionsForTTModeTwinklyRaiseBrightness { return [self needsConnection]; }
- (BOOL)shouldUseModeOptionsForTTModeTwinklyLowerBrightness { return [self needsConnection]; }
- (BOOL)shouldUseModeOptionsForTTModeTwinklySleep { return [self needsConnection]; }

#pragma mark - Action Titles

// Title methods run without an action, so read the effect options for the labeled direction.
- (NSString *)titleInDirection:(TTModeDirection)direction buttonMoment:(TTButtonMoment)buttonMoment {
    NSString *actionName = [self actionNameInDirection:direction];
    if (self.action.batchActionKey || ![actionName isEqualToString:@"TTModeTwinklyEffect"]) {
        return [super titleInDirection:direction buttonMoment:buttonMoment];
    }
    TTAction *previousAction = self.action;
    TTAction *action = [[TTAction alloc] initWithActionName:actionName direction:direction];
    action.mode = self;
    self.action = action;
    NSString *title = [super titleInDirection:direction buttonMoment:buttonMoment];
    self.action = previousAction;
    return title;
}

- (NSString *)titleTTModeTwinklyToggle {
    return TTText(@"Toggle on/off");
}

- (NSString *)titleTTModeTwinklyTurnOn {
    return TTText(@"Turn on");
}

- (NSString *)titleTTModeTwinklyTurnOff {
    return TTText(@"Turn off");
}

- (NSString *)effectTitleForOption:(NSString *)effectOption titleOption:(NSString *)titleOption {
    NSString *effectId = [self.action optionValue:effectOption inDirection:self.action.direction];
    if (![effectId isKindOfClass:[NSString class]] || !effectId.length) return nil;
    NSString *title = [self.action optionValue:titleOption inDirection:self.action.direction];
    return [TTModeTwinklyDevice displayNameForEffect:@{kTwinklyEffectId: effectId,
                                                       kTwinklyEffectName: [title isKindOfClass:[NSString class]] ? title : @""}];
}

- (NSString *)titleTTModeTwinklyEffect {
    return [self effectTitleForOption:kTwinklyEffect titleOption:kTwinklyEffectTitle] ?: TTText(@"Trigger effect");
}

- (NSString *)doubleTitleTTModeTwinklyEffect {
    return [self effectTitleForOption:kTwinklyDoubleTapEffect titleOption:kTwinklyDoubleTapEffectTitle] ?: TTText(@"Effect 2");
}

- (NSString *)titleTTModeTwinklyNextEffect {
    return TTText(@"Next effect");
}

- (NSString *)doubleTitleTTModeTwinklyNextEffect {
    return TTText(@"Previous effect");
}

- (NSString *)titleTTModeTwinklyRaiseBrightness {
    return TTText(@"Raise brightness");
}

- (NSString *)titleTTModeTwinklyLowerBrightness {
    return TTText(@"Lower brightness");
}

- (NSString *)titleTTModeTwinklySleep {
    return TTText(@"Sleep");
}

- (NSString *)doubleTitleTTModeTwinklySleep {
    return TTText(@"Sleep fast");
}

#pragma mark - Action Images

- (NSString *)imageTTModeTwinklyToggle {
    return @"nanoleaf_toggle.png";
}

- (NSString *)imageTTModeTwinklyTurnOn {
    return @"electrical_connected.png";
}

- (NSString *)imageTTModeTwinklyTurnOff {
    return @"electrical_disconnected.png";
}

- (NSString *)imageTTModeTwinklyEffect {
    return @"nanoleaf_scene.png";
}

- (NSString *)imageTTModeTwinklyNextEffect {
    return @"next.png";
}

- (NSString *)imageTTModeTwinklyRaiseBrightness {
    return @"nanoleaf_brightness_up.png";
}

- (NSString *)imageTTModeTwinklyLowerBrightness {
    return @"nanoleaf_brightness_down.png";
}

- (NSString *)imageTTModeTwinklySleep {
    return @"nanoleaf_sleep.png";
}

#pragma mark - Defaults

- (NSString *)defaultNorth {
    return @"TTModeTwinklyToggle";
}

- (NSString *)defaultEast {
    return @"TTModeTwinklyRaiseBrightness";
}

- (NSString *)defaultWest {
    return @"TTModeTwinklyLowerBrightness";
}

- (NSString *)defaultSouth {
    return @"TTModeTwinklySleep";
}

#pragma mark - Running actions

- (NSArray<TTModeTwinklyDevice *> *)targetDevices {
    return [TTModeTwinkly devicesForSelection:[self.action optionValue:kTwinklySelectedDevices]];
}

+ (TTTwinklyCompletion)logger:(NSString *)action device:(TTModeTwinklyDevice *)device {
    return ^(NSError *error) {
        if (error) {
            NSLog(@" ---> Twinkly %@ failed on %@: %@", action, device, error.localizedDescription);
        } else {
            NSLog(@" ---> Twinkly %@ on %@", action, device.name);
        }
    };
}

- (void)runTTModeTwinklyToggle {
    NSArray<TTModeTwinklyDevice *> *devices = [self targetDevices];
    dispatch_group_t group = dispatch_group_create();
    for (TTModeTwinklyDevice *device in devices) {
        dispatch_group_enter(group);
        [device refreshStateWithCompletion:^(NSError *error) {
            dispatch_group_leave(group);
        }];
    }
    dispatch_group_notify(group, dispatch_get_main_queue(), ^{
        // Lights toggle together: if any is on, turn them all off.
        BOOL anyOn = NO;
        for (TTModeTwinklyDevice *device in devices) {
            if (device.reachable && [device isOn]) anyOn = YES;
        }
        for (TTModeTwinklyDevice *device in devices) {
            if (!device.reachable) continue;
            if (anyOn) {
                [device turnOffWithCompletion:[TTModeTwinkly logger:@"off" device:device]];
            } else {
                [device turnOnWithCompletion:[TTModeTwinkly logger:@"on" device:device]];
            }
        }
    });
}

- (void)runTTModeTwinklyTurnOn {
    for (TTModeTwinklyDevice *device in [self targetDevices]) {
        [device turnOnWithCompletion:[TTModeTwinkly logger:@"on" device:device]];
    }
}

- (void)runTTModeTwinklyTurnOff {
    for (TTModeTwinklyDevice *device in [self targetDevices]) {
        [device turnOffWithCompletion:[TTModeTwinkly logger:@"off" device:device]];
    }
}

- (void)playEffectFromOption:(NSString *)effectOption titleOption:(NSString *)titleOption fallbackIndex:(NSUInteger)fallbackIndex {
    NSArray<TTModeTwinklyDevice *> *devices = [self targetDevices];
    NSString *effectId = [self.action optionValue:effectOption];
    NSDictionary *effect;
    if ([effectId isKindOfClass:[NSString class]] && effectId.length) {
        NSString *title = [self.action optionValue:titleOption];
        effect = @{kTwinklyEffectId: effectId,
                   kTwinklyEffectName: [title isKindOfClass:[NSString class]] ? title : @""};
    } else {
        // Not chosen yet (twelve-button mode has no options panel): use the options panel's default.
        NSArray<NSDictionary *> *effects = [TTModeTwinkly effectsForDevices:devices];
        if (!effects.count) {
            NSLog(@" ---> No Twinkly effect selected");
            return;
        }
        effect = effects[MIN(fallbackIndex, effects.count - 1)];
    }
    effectId = effect[kTwinklyEffectId];
    for (TTModeTwinklyDevice *device in devices) {
        [device playEffect:effect completion:[TTModeTwinkly logger:[@"effect " stringByAppendingString:effectId] device:device]];
    }
}

- (void)runTTModeTwinklyEffect {
    [self playEffectFromOption:kTwinklyEffect titleOption:kTwinklyEffectTitle fallbackIndex:0];
}

- (void)doubleRunTTModeTwinklyEffect {
    [self playEffectFromOption:kTwinklyDoubleTapEffect titleOption:kTwinklyDoubleTapEffectTitle fallbackIndex:1];
}

- (BOOL)shouldIgnoreSingleBeforeDoubleTTModeTwinklyEffect {
    return YES;
}

// Steps through the effects the lights share, starting from what the first lit light plays.
- (void)stepEffectBy:(NSInteger)offset {
    NSArray<TTModeTwinklyDevice *> *devices = [self targetDevices];
    dispatch_group_t group = dispatch_group_create();
    for (TTModeTwinklyDevice *device in devices) {
        dispatch_group_enter(group);
        [device refreshStateWithCompletion:^(NSError *error) {
            dispatch_group_leave(group);
        }];
    }
    dispatch_group_notify(group, dispatch_get_main_queue(), ^{
        NSArray<NSDictionary *> *effects = [TTModeTwinkly effectsForDevices:devices];
        if (!effects.count) {
            NSLog(@" ---> No Twinkly effects to step through");
            return;
        }
        NSString *currentId = nil;
        for (TTModeTwinklyDevice *device in devices) {
            if (device.reachable && [device isOn] && device.currentEffectId) {
                currentId = device.currentEffectId;
                break;
            }
        }
        NSUInteger index = [[effects valueForKey:kTwinklyEffectId] indexOfObject:currentId ?: @""];
        NSInteger next = index == NSNotFound ? (offset > 0 ? 0 : (NSInteger)effects.count - 1) :
            (((NSInteger)index + offset) % (NSInteger)effects.count + (NSInteger)effects.count) % (NSInteger)effects.count;
        NSDictionary *effect = effects[next];
        for (TTModeTwinklyDevice *device in devices) {
            if (!device.reachable) continue;
            [device playEffect:effect completion:[TTModeTwinkly logger:[@"effect " stringByAppendingString:effect[kTwinklyEffectId]] device:device]];
        }
    });
}

- (void)runTTModeTwinklyNextEffect {
    [self stepEffectBy:1];
}

- (void)doubleRunTTModeTwinklyNextEffect {
    [self stepEffectBy:-1];
}

- (void)changeBrightnessBy:(NSInteger)delta {
    for (TTModeTwinklyDevice *device in [self targetDevices]) {
        [device adjustBrightnessBy:delta completion:[TTModeTwinkly logger:@"brightness" device:device]];
    }
}

- (void)runTTModeTwinklyRaiseBrightness {
    [self changeBrightnessBy:kTwinklyBrightnessStep];
}

- (void)doubleRunTTModeTwinklyRaiseBrightness {
    [self changeBrightnessBy:kTwinklyBrightnessStep * 2];
}

- (void)runTTModeTwinklyLowerBrightness {
    [self changeBrightnessBy:-kTwinklyBrightnessStep];
}

- (void)doubleRunTTModeTwinklyLowerBrightness {
    [self changeBrightnessBy:-kTwinklyBrightnessStep * 2];
}

- (void)sleepWithDurationOption:(NSString *)option fallback:(NSInteger)fallback {
    id value = [self.action optionValue:option];
    NSInteger duration = [value isKindOfClass:[NSNumber class]] ? [value integerValue] : fallback;
    for (TTModeTwinklyDevice *device in [self targetDevices]) {
        [device fadeOutOverDuration:duration completion:[TTModeTwinkly logger:@"sleep" device:device]];
    }
}

- (void)runTTModeTwinklySleep {
    [self sleepWithDurationOption:kTwinklyDuration fallback:30];
}

- (void)doubleRunTTModeTwinklySleep {
    [self sleepWithDurationOption:kTwinklyDoubleTapDuration fallback:2];
}

- (BOOL)shouldIgnoreSingleBeforeDoubleTTModeTwinklySleep {
    return YES;
}

@end
