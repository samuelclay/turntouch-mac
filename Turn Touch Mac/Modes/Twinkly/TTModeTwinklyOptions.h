//
//  TTModeTwinklyOptions.h
//  Turn Touch Mac
//
//  Created by Samuel Clay on 11/28/26.
//  Copyright © 2026 Turn Touch. All rights reserved.
//
//  Options views for Twinkly, built in code. The options panel looks up
//  "<Mode>Options" and "<Action>Options" classes by name.
//

#import "TTOptionsDetailViewController.h"

@interface TTModeTwinklyOptionsBase : TTOptionsDetailViewController
@end

// Search for lights and show each saved light's status.
@interface TTModeTwinklyOptions : TTModeTwinklyOptionsBase
@end

// Choose which lights an action controls.
@interface TTModeTwinklyActionOptions : TTModeTwinklyOptionsBase
@end

@interface TTModeTwinklyToggleOptions : TTModeTwinklyActionOptions
@end
@interface TTModeTwinklyTurnOnOptions : TTModeTwinklyActionOptions
@end
@interface TTModeTwinklyTurnOffOptions : TTModeTwinklyActionOptions
@end
@interface TTModeTwinklyRaiseBrightnessOptions : TTModeTwinklyActionOptions
@end
@interface TTModeTwinklyLowerBrightnessOptions : TTModeTwinklyActionOptions
@end
@interface TTModeTwinklyEffectOptions : TTModeTwinklyActionOptions
@end
@interface TTModeTwinklySleepOptions : TTModeTwinklyActionOptions
@end
