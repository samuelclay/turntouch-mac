//
//  TTModeTwinkly.h
//  Turn Touch Mac
//
//  Created by Samuel Clay on 11/28/26.
//  Copyright © 2026 Turn Touch. All rights reserved.
//
//  Twinkly smart lights. Every Twinkly found on the local network is saved;
//  each action controls all of them unless its options pick specific lights.
//

#import "TTMode.h"
#import "TTModeTwinklyDevice.h"

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSUInteger, TTTwinklyState) {
    TWINKLY_STATE_NOT_CONNECTED,
    TWINKLY_STATE_SEARCHING,
    TWINKLY_STATE_CONNECTED,
};

// Posted on the main queue when the list of lights, a light's state, or the search state changes.
extern NSString *const TTModeTwinklyDidChangeNotification;

// Action options
extern NSString *const kTwinklySelectedDevices;
extern NSString *const kTwinklyEffect;
extern NSString *const kTwinklyEffectTitle;
extern NSString *const kTwinklyDoubleTapEffect;
extern NSString *const kTwinklyDoubleTapEffectTitle;
extern NSString *const kTwinklyDuration;
extern NSString *const kTwinklyDoubleTapDuration;

extern NSInteger const kTwinklyBrightnessStep;

@interface TTModeTwinkly : TTMode

+ (TTTwinklyState)twinklyState;
+ (NSArray<TTModeTwinklyDevice *> *)devices;
+ (nullable NSString *)lastSearchMessage;

+ (void)searchForDevices;
+ (void)refreshDevices;
+ (void)forgetDevice:(TTModeTwinklyDevice *)device;
+ (void)storeDevices;

+ (void)deviceDidChange:(TTModeTwinklyDevice *)device;
+ (void)deviceBecameUnreachable:(TTModeTwinklyDevice *)device;

// Groups are dictionaries {"id", "name", "lights": [light ids]}. Lights synced in the Twinkly
// app form "twinkly:<uid>" groups (renamable); groups made in Turn Touch are "group:<uuid>".
+ (NSArray<NSDictionary *> *)groups;
+ (NSArray<TTModeTwinklyDevice *> *)devicesInGroup:(NSDictionary *)group;
+ (BOOL)isCustomGroup:(NSDictionary *)group;
+ (void)saveGroupNamed:(NSString *)name lights:(NSArray<NSString *> *)lightIds groupId:(nullable NSString *)groupId;
+ (void)deleteGroup:(NSDictionary *)group;

// A selection lists light ids and group ids. Nil, or one naming nothing saved, means every light.
+ (NSArray<TTModeTwinklyDevice *> *)devicesForSelection:(nullable id)selection;
// The lights a selection names, without falling back to every light.
+ (NSArray<TTModeTwinklyDevice *> *)devicesMatchingSelection:(NSArray *)selection;
+ (NSArray<NSDictionary *> *)effectsForDevices:(NSArray<TTModeTwinklyDevice *> *)devices;

@end

NS_ASSUME_NONNULL_END
