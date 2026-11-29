//
//  TTModeTwinklyOptions.m
//  Turn Touch Mac
//
//  Created by Samuel Clay on 11/28/26.
//  Copyright © 2026 Turn Touch. All rights reserved.
//

#import "TTModeTwinklyOptions.h"
#import "TTModeTwinkly.h"
#import "TTOptionsDetailView.h"

static NSFont *TTTwinklyFont(CGFloat size) {
    return [NSFont fontWithName:@"Effra" size:size] ?: [NSFont systemFontOfSize:size];
}

static CGFloat const kTwinklyWrapWidth = 320;

@interface TTTwinklyStatusDot : NSView
@property (nonatomic, strong) NSColor *color;
@end

@implementation TTTwinklyStatusDot
- (NSSize)intrinsicContentSize {
    return NSMakeSize(8, 8);
}
- (void)drawRect:(NSRect)dirtyRect {
    [self.color setFill];
    [[NSBezierPath bezierPathWithOvalInRect:self.bounds] fill];
}
@end

#pragma mark - Base

@interface TTModeTwinklyOptionsBase ()

@property (nonatomic, strong) NSStackView *stack;
@property (nonatomic, copy) NSString *signature;

@end

@implementation TTModeTwinklyOptionsBase

- (void)loadView {
    TTOptionsDetailView *view = [[TTOptionsDetailView alloc] initWithFrame:NSMakeRect(0, 0, 360, 80)];
    view.appearance = [NSAppearance appearanceNamed:NSAppearanceNameAqua];

    self.stack = [NSStackView stackViewWithViews:@[]];
    self.stack.orientation = NSUserInterfaceLayoutOrientationVertical;
    self.stack.alignment = NSLayoutAttributeLeading;
    self.stack.spacing = 8;
    self.stack.translatesAutoresizingMaskIntoConstraints = NO;
    [self.stack setHuggingPriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationVertical];
    [view addSubview:self.stack];
    // The panel sizes options to their content; fill its 380-point width like the
    // other options. Below required, so the narrower settings window still fits.
    NSLayoutConstraint *panelWidth = [view.widthAnchor constraintEqualToConstant:380];
    panelWidth.priority = 999;
    panelWidth.active = YES;
    [NSLayoutConstraint activateConstraints:@[
        [self.stack.topAnchor constraintEqualToAnchor:view.topAnchor constant:14],
        [self.stack.leadingAnchor constraintEqualToAnchor:view.leadingAnchor constant:20],
        [self.stack.trailingAnchor constraintEqualToAnchor:view.trailingAnchor constant:-20],
        [self.stack.bottomAnchor constraintEqualToAnchor:view.bottomAnchor constant:-14],
    ]];
    self.view = view;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(twinklyDidChange:)
                                                 name:TTModeTwinklyDidChangeNotification
                                               object:nil];
    [self rebuild];
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)twinklyDidChange:(NSNotification *)notification {
    NSString *signature = [self contentSignature];
    if (signature && [signature isEqualToString:self.signature]) return;
    [self rebuild];
}

// Subclasses return a summary of what they display, so status updates that
// don't change it leave the controls alone. nil rebuilds on every change.
- (NSString *)contentSignature {
    return nil;
}

- (void)rebuild {
    self.signature = [self contentSignature];
    for (NSView *view in [self.stack.arrangedSubviews copy]) {
        [self.stack removeArrangedSubview:view];
        [view removeFromSuperview];
    }
    [self buildContent];
}

- (void)buildContent {
}

#pragma mark Views

- (void)addView:(NSView *)view fullWidth:(BOOL)fullWidth {
    [self.stack addArrangedSubview:view];
    if (fullWidth) {
        [view.widthAnchor constraintEqualToAnchor:self.stack.widthAnchor].active = YES;
    }
}

- (NSTextField *)labelWithText:(NSString *)text size:(CGFloat)size color:(NSColor *)color wraps:(BOOL)wraps {
    NSTextField *label = wraps ? [NSTextField wrappingLabelWithString:text] : [NSTextField labelWithString:text];
    label.font = TTTwinklyFont(size);
    label.textColor = color;
    label.selectable = NO;
    if (wraps) label.preferredMaxLayoutWidth = kTwinklyWrapWidth;
    return label;
}

- (NSButton *)buttonWithTitle:(NSString *)title action:(SEL)action {
    NSButton *button = [NSButton buttonWithTitle:title target:self action:action];
    button.bezelStyle = NSBezelStyleRounded;
    button.font = TTTwinklyFont(13);
    return button;
}

- (NSProgressIndicator *)spinner {
    NSProgressIndicator *spinner = [[NSProgressIndicator alloc] init];
    spinner.style = NSProgressIndicatorStyleSpinning;
    spinner.controlSize = NSControlSizeSmall;
    spinner.displayedWhenStopped = NO;
    [spinner startAnimation:nil];
    return spinner;
}

- (void)refreshButtonTitles {
    TTBackgroundView *backgroundView = NSAppDelegate.panelController.backgroundView;
    [backgroundView.diamondLabels setNeedsDisplay:YES];
    for (NSView *view in backgroundView.batchActionStackView.subviews) {
        [view setNeedsDisplay:YES];
    }
}

@end

#pragma mark - Mode options

@implementation TTModeTwinklyOptions

- (void)viewDidLoad {
    [super viewDidLoad];
    [TTModeTwinkly refreshDevices];
}

- (void)buildContent {
    TTTwinklyState state = [TTModeTwinkly twinklyState];
    NSArray<TTModeTwinklyDevice *> *devices = [TTModeTwinkly devices];

    // Shown in place of an action's options until a light is found; switch over once one is.
    if (devices.count && self.menuType == ACTION_MENU_TYPE && !self.action.batchActionKey) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [NSAppDelegate.panelController.backgroundView.optionsView redrawOptions];
        });
    }

    if (!devices.count) {
        self.stack.alignment = NSLayoutAttributeCenterX;
        if (state == TWINKLY_STATE_SEARCHING) {
            [self addView:[self spinner] fullWidth:NO];
            [self addView:[self centeredLabel:TTText(@"Searching for Twinkly lights...") size:14 color:NSColor.labelColor] fullWidth:YES];
            [self addView:[self centeredLabel:TTText(@"Looking on your Wi-Fi network.") size:11 color:NSColor.secondaryLabelColor] fullWidth:YES];
        } else {
            NSString *title = [TTModeTwinkly lastSearchMessage] ?: TTText(@"Find your Twinkly lights");
            [self addView:[self centeredLabel:title size:14 color:NSColor.labelColor] fullWidth:YES];
            [self addView:[self centeredLabel:TTText(@"Make sure your Twinkly lights are plugged in and connected to the same Wi-Fi network as this Mac.")
                                         size:11 color:NSColor.secondaryLabelColor] fullWidth:YES];
            [self addView:[self buttonWithTitle:TTText(@"Search for Twinkly lights") action:@selector(search:)] fullWidth:NO];
        }
        return;
    }

    self.stack.alignment = NSLayoutAttributeLeading;
    NSArray<NSDictionary *> *groups = [TTModeTwinkly groups];
    if (groups.count) {
        [self addView:[self sectionLabel:TTText(@"Groups")] fullWidth:NO];
        for (NSDictionary *group in groups) {
            [self addView:[self rowForGroup:group] fullWidth:YES];
        }
        [self addView:[self sectionLabel:TTText(@"Lights")] fullWidth:NO];
    }
    for (TTModeTwinklyDevice *device in devices) {
        [self addView:[self rowForDevice:device] fullWidth:YES];
    }

    if (state == TWINKLY_STATE_SEARCHING) {
        NSStackView *searching = [NSStackView stackViewWithViews:@[[self spinner],
            [self labelWithText:TTText(@"Searching for Twinkly lights...") size:12 color:NSColor.secondaryLabelColor wraps:NO]]];
        searching.spacing = 6;
        [self addView:searching fullWidth:NO];
    } else {
        NSStackView *buttons = [NSStackView stackViewWithViews:@[
            [self buttonWithTitle:TTText(@"Search for new lights") action:@selector(search:)],
            [self buttonWithTitle:TTText(@"New group...") action:@selector(newGroup:)]]];
        buttons.spacing = 8;
        [self addView:buttons fullWidth:NO];
    }
}

- (NSTextField *)sectionLabel:(NSString *)text {
    return [self labelWithText:text size:12 color:NSColor.secondaryLabelColor wraps:NO];
}

- (NSString *)statusForGroup:(NSDictionary *)group {
    NSArray<TTModeTwinklyDevice *> *members = [TTModeTwinkly devicesInGroup:group];
    NSString *count = [NSString stringWithFormat:TTText(@"Lights: %@"), @(members.count)];
    NSUInteger on = [[members filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(TTModeTwinklyDevice *device, NSDictionary *bindings) {
        return device.reachable && [device isOn];
    }]] count];
    NSString *state = on == 0 ? TTText(@"Off") : on == members.count ? TTText(@"On") : TTText(@"Partly on");
    return members.count ? [@[count, state] componentsJoinedByString:@" · "] : count;
}

- (NSButton *)rowButton:(NSString *)title action:(SEL)action identifier:(NSString *)identifier {
    NSButton *button = [NSButton buttonWithTitle:title target:self action:action];
    button.bordered = NO;
    button.font = TTTwinklyFont(11);
    button.contentTintColor = NSColor.secondaryLabelColor;
    button.identifier = identifier;
    [button setContentHuggingPriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationHorizontal];
    return button;
}

- (NSView *)rowWithDot:(NSColor *)color title:(NSString *)title status:(NSString *)status buttons:(NSArray<NSButton *> *)buttons {
    TTTwinklyStatusDot *dot = [[TTTwinklyStatusDot alloc] init];
    dot.color = color;
    [dot setContentHuggingPriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationHorizontal];

    NSTextField *name = [self labelWithText:title size:14 color:NSColor.labelColor wraps:NO];
    name.lineBreakMode = NSLineBreakByTruncatingTail;
    [name setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
    NSTextField *detail = [self labelWithText:status size:11 color:NSColor.secondaryLabelColor wraps:NO];
    detail.lineBreakMode = NSLineBreakByTruncatingTail;
    [detail setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
    NSStackView *text = [NSStackView stackViewWithViews:@[name, detail]];
    text.orientation = NSUserInterfaceLayoutOrientationVertical;
    text.alignment = NSLayoutAttributeLeading;
    text.spacing = 1;
    [text setContentHuggingPriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];

    NSStackView *row = [[NSStackView alloc] init];
    row.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    row.alignment = NSLayoutAttributeCenterY;
    row.spacing = 10;
    [row addView:dot inGravity:NSStackViewGravityLeading];
    [row addView:text inGravity:NSStackViewGravityLeading];
    for (NSButton *button in buttons) [row addView:button inGravity:NSStackViewGravityTrailing];
    return row;
}

- (NSView *)rowForGroup:(NSDictionary *)group {
    NSArray<TTModeTwinklyDevice *> *members = [TTModeTwinkly devicesInGroup:group];
    BOOL anyOn = NO, allMissing = members.count > 0;
    for (TTModeTwinklyDevice *device in members) {
        if (device.reachable && [device isOn]) anyOn = YES;
        if (device.reachable || !device.checked) allMissing = NO;
    }
    NSColor *color = anyOn ? NSColor.systemGreenColor : allMissing ? NSColor.systemRedColor : NSColor.tertiaryLabelColor;
    NSString *name = [group[@"name"] length] ? group[@"name"] : TTText(@"Group");
    NSMutableArray *buttons = [NSMutableArray array];
    if ([TTModeTwinkly isCustomGroup:group]) {
        [buttons addObject:[self rowButton:TTText(@"Edit") action:@selector(editGroup:) identifier:group[@"id"]]];
        [buttons addObject:[self rowButton:TTText(@"Delete") action:@selector(deleteGroup:) identifier:group[@"id"]]];
    } else {
        NSButton *rename = [self rowButton:TTText(@"Rename") action:@selector(editGroup:) identifier:group[@"id"]];
        rename.toolTip = TTText(@"These lights are synced as a group in the Twinkly app.");
        [buttons addObject:rename];
    }
    NSView *row = [self rowWithDot:color title:name status:[self statusForGroup:group] buttons:buttons];
    row.toolTip = [[members valueForKey:@"name"] componentsJoinedByString:@", "];
    return row;
}

- (NSDictionary *)groupWithIdentifier:(NSString *)identifier {
    for (NSDictionary *group in [TTModeTwinkly groups]) {
        if ([group[@"id"] isEqualToString:identifier]) return group;
    }
    return nil;
}

- (IBAction)newGroup:(id)sender {
    [self showEditorForGroup:nil];
}

- (IBAction)editGroup:(NSButton *)sender {
    NSDictionary *group = [self groupWithIdentifier:sender.identifier];
    if (group) [self showEditorForGroup:group];
}

- (IBAction)deleteGroup:(NSButton *)sender {
    NSDictionary *group = [self groupWithIdentifier:sender.identifier];
    if (group) [TTModeTwinkly deleteGroup:group];
}

- (void)showEditorForGroup:(NSDictionary *)group {
    BOOL custom = !group || [TTModeTwinkly isCustomGroup:group];
    NSAlert *alert = [[NSAlert alloc] init];
    alert.messageText = !group ? TTText(@"New group") : custom ? TTText(@"Edit group") : TTText(@"Rename group");
    alert.informativeText = custom ? TTText(@"Name the group and choose its lights.") :
                                     TTText(@"These lights are synced as a group in the Twinkly app, which manages its lights.");
    [alert addButtonWithTitle:TTText(@"Save")];
    [alert addButtonWithTitle:TTText(@"Cancel")];

    NSTextField *nameField = [NSTextField textFieldWithString:group[@"name"] ?: @""];
    nameField.placeholderString = TTText(@"Group name");
    [nameField.widthAnchor constraintEqualToConstant:260].active = YES;
    NSMutableArray<NSView *> *views = [NSMutableArray arrayWithObject:nameField];
    NSMutableArray<NSButton *> *checkboxes = [NSMutableArray array];
    if (custom) {
        for (TTModeTwinklyDevice *device in [TTModeTwinkly devices]) {
            NSButton *checkbox = [NSButton checkboxWithTitle:device.name target:nil action:nil];
            checkbox.identifier = device.identifier;
            checkbox.state = [group[@"lights"] containsObject:device.identifier] ? NSControlStateValueOn : NSControlStateValueOff;
            [checkboxes addObject:checkbox];
            [views addObject:checkbox];
        }
    }
    NSStackView *accessory = [NSStackView stackViewWithViews:views];
    accessory.orientation = NSUserInterfaceLayoutOrientationVertical;
    accessory.alignment = NSLayoutAttributeLeading;
    accessory.spacing = 6;
    accessory.frame = NSMakeRect(0, 0, 260, accessory.fittingSize.height);
    alert.accessoryView = accessory;
    alert.window.initialFirstResponder = nameField;

    // Keep the menu bar panel open while the sheet-less alert has focus.
    NSAppDelegate.panelController.preventClosing = YES;
    NSModalResponse response = [alert runModal];
    NSAppDelegate.panelController.preventClosing = NO;
    if (response != NSAlertFirstButtonReturn) return;

    NSString *name = [nameField.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    NSArray *lights = [[checkboxes filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"state == %d", NSControlStateValueOn]]
                       valueForKey:@"identifier"];
    if (custom && !lights.count) {
        NSBeep();
        return;
    }
    [TTModeTwinkly saveGroupNamed:name.length ? name : (custom ? TTText(@"Group") : @"")
                           lights:lights groupId:group[@"id"]];
}

- (NSTextField *)centeredLabel:(NSString *)text size:(CGFloat)size color:(NSColor *)color {
    NSTextField *label = [self labelWithText:text size:size color:color wraps:YES];
    label.alignment = NSTextAlignmentCenter;
    return label;
}

- (NSString *)statusForDevice:(TTModeTwinklyDevice *)device {
    if (!device.reachable) {
        return device.checked ? TTText(@"Not responding") : TTText(@"Checking...");
    }
    if (![device isOn]) return TTText(@"Off");
    NSMutableArray *parts = [NSMutableArray arrayWithObject:TTText(@"On")];
    if (device.currentEffectName.length) [parts addObject:device.currentEffectName];
    if (device.brightness >= 0) [parts addObject:[NSString stringWithFormat:@"%ld%%", (long)device.brightness]];
    return [parts componentsJoinedByString:@" · "];
}

- (NSView *)rowForDevice:(TTModeTwinklyDevice *)device {
    TTTwinklyStatusDot *dot = [[TTTwinklyStatusDot alloc] init];
    dot.color = !device.reachable ? (device.checked ? NSColor.systemRedColor : NSColor.tertiaryLabelColor) :
                [device isOn] ? NSColor.systemGreenColor : NSColor.tertiaryLabelColor;
    [dot setContentHuggingPriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationHorizontal];

    NSTextField *name = [self labelWithText:device.name size:14 color:NSColor.labelColor wraps:NO];
    name.lineBreakMode = NSLineBreakByTruncatingTail;
    [name setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
    NSTextField *status = [self labelWithText:[self statusForDevice:device] size:11 color:NSColor.secondaryLabelColor wraps:NO];
    status.lineBreakMode = NSLineBreakByTruncatingTail;
    [status setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
    NSStackView *text = [NSStackView stackViewWithViews:@[name, status]];
    text.orientation = NSUserInterfaceLayoutOrientationVertical;
    text.alignment = NSLayoutAttributeLeading;
    text.spacing = 1;
    [text setContentHuggingPriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];

    NSButton *forget = [NSButton buttonWithTitle:TTText(@"Forget") target:self action:@selector(forget:)];
    forget.bordered = NO;
    forget.font = TTTwinklyFont(11);
    forget.contentTintColor = NSColor.secondaryLabelColor;
    forget.identifier = device.identifier;
    forget.toolTip = TTText(@"Stop controlling this light. Searching again finds it.");
    [forget setContentHuggingPriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationHorizontal];

    NSStackView *row = [[NSStackView alloc] init];
    row.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    row.alignment = NSLayoutAttributeCenterY;
    row.spacing = 10;
    [row addView:dot inGravity:NSStackViewGravityLeading];
    [row addView:text inGravity:NSStackViewGravityLeading];
    [row addView:forget inGravity:NSStackViewGravityTrailing];
    row.toolTip = [NSString stringWithFormat:@"%@ · %@", device.ipAddress, device.productCode ?: @"Twinkly"];
    return row;
}

- (IBAction)search:(id)sender {
    [TTModeTwinkly searchForDevices];
}

- (IBAction)forget:(NSButton *)sender {
    for (TTModeTwinklyDevice *device in [TTModeTwinkly devices]) {
        if ([device.identifier isEqualToString:sender.identifier]) {
            [TTModeTwinkly forgetDevice:device];
            break;
        }
    }
}

@end

#pragma mark - Action options

@implementation TTModeTwinklyActionOptions

- (NSString *)contentSignature {
    // Rebuild when lights, groups or effects change, not on every status update.
    NSMutableArray *parts = [NSMutableArray array];
    for (TTModeTwinklyDevice *device in [TTModeTwinkly devices]) {
        [parts addObject:device.identifier];
        [parts addObject:device.name];
        [parts addObjectsFromArray:[device.effects valueForKey:kTwinklyEffectId]];
    }
    for (NSDictionary *group in [TTModeTwinkly groups]) {
        [parts addObject:group[@"id"]];
        [parts addObject:group[@"name"]];
        [parts addObjectsFromArray:group[@"lights"]];
    }
    return [parts componentsJoinedByString:@"|"];
}

- (NSArray<TTModeTwinklyDevice *> *)selectedDevices {
    return [TTModeTwinkly devicesForSelection:[self.action optionValue:kTwinklySelectedDevices]];
}

// The saved list of light and group ids, or nil when the action controls every light.
- (NSArray<NSString *> *)savedSelection {
    id selection = [self.action optionValue:kTwinklySelectedDevices];
    if (![selection isKindOfClass:[NSArray class]] || ![TTModeTwinkly devicesMatchingSelection:selection].count) return nil;
    return selection;
}

- (void)buildContent {
    [self buildActionContent];

    NSArray<TTModeTwinklyDevice *> *devices = [TTModeTwinkly devices];
    NSArray<NSDictionary *> *groups = [TTModeTwinkly groups];
    if (devices.count < 2 && !groups.count) return;

    NSArray<NSString *> *selection = [self savedSelection];
    NSMutableSet<NSString *> *viaGroups = [NSMutableSet set];
    if (groups.count) {
        [self addView:[self labelWithText:TTText(@"Groups") size:12 color:NSColor.secondaryLabelColor wraps:NO] fullWidth:NO];
        for (NSDictionary *group in groups) {
            BOOL selected = [selection containsObject:group[@"id"]];
            if (selected) [viaGroups addObjectsFromArray:group[@"lights"]];
            NSString *title = [group[@"name"] length] ? group[@"name"] : TTText(@"Group");
            [self addView:[self checkboxWithTitle:title identifier:group[@"id"] on:selected] fullWidth:NO];
        }
    }
    [self addView:[self labelWithText:TTText(@"Lights") size:12 color:NSColor.secondaryLabelColor wraps:NO] fullWidth:NO];
    for (TTModeTwinklyDevice *device in devices) {
        BOOL inGroup = [viaGroups containsObject:device.identifier] && ![selection containsObject:device.identifier];
        NSButton *checkbox = [self checkboxWithTitle:device.name identifier:device.identifier
                                                  on:!selection || [selection containsObject:device.identifier] || inGroup];
        if (inGroup) {
            checkbox.enabled = NO;
            checkbox.toolTip = TTText(@"Included in a selected group.");
        }
        [self addView:checkbox fullWidth:NO];
    }
}

- (NSButton *)checkboxWithTitle:(NSString *)title identifier:(NSString *)identifier on:(BOOL)on {
    NSButton *checkbox = [NSButton checkboxWithTitle:title target:self action:@selector(toggleItem:)];
    checkbox.font = TTTwinklyFont(13);
    checkbox.state = on ? NSControlStateValueOn : NSControlStateValueOff;
    checkbox.identifier = identifier;
    return checkbox;
}

- (void)buildActionContent {
}

- (IBAction)toggleItem:(NSButton *)sender {
    BOOL isGroup = [sender.identifier hasPrefix:@"twinkly:"] || [sender.identifier hasPrefix:@"group:"];
    NSArray *allLights = [[TTModeTwinkly devices] valueForKey:@"identifier"];
    // Choosing a group while every light is selected narrows the action to that group.
    NSMutableArray<NSString *> *items = [([self savedSelection] ?: (isGroup ? @[] : allLights)) mutableCopy];
    if (sender.state == NSControlStateValueOn) {
        if (![items containsObject:sender.identifier]) [items addObject:sender.identifier];
    } else {
        [items removeObject:sender.identifier];
    }
    if (![TTModeTwinkly devicesMatchingSelection:items].count) {
        // A button always controls at least one light.
        sender.state = sender.state == NSControlStateValueOn ? NSControlStateValueOff : NSControlStateValueOn;
        NSBeep();
        return;
    }
    // Saving no selection means every light, including lights found later.
    BOOL everyLight = [[NSSet setWithArray:items] isEqualToSet:[NSSet setWithArray:allLights]];
    [self.action changeActionOption:kTwinklySelectedDevices to:everyLight ? nil : items];
    [self rebuild];
    [self selectedDevicesDidChange];
}

- (void)selectedDevicesDidChange {
}

@end

@implementation TTModeTwinklyToggleOptions
@end
@implementation TTModeTwinklyTurnOnOptions
@end
@implementation TTModeTwinklyTurnOffOptions
@end
@implementation TTModeTwinklyRaiseBrightnessOptions
@end
@implementation TTModeTwinklyLowerBrightnessOptions
@end

#pragma mark - Effect options

@interface TTModeTwinklyEffectOptions ()

@property (nonatomic, strong) NSPopUpButton *singlePopup;
@property (nonatomic, strong) NSPopUpButton *doublePopup;
@property (nonatomic) BOOL refreshing;

@end

@implementation TTModeTwinklyEffectOptions

- (NSString *)contentSignature {
    return [[super contentSignature] stringByAppendingFormat:@"|%d", self.refreshing];
}

- (void)buildActionContent {
    NSArray<NSDictionary *> *effects = [TTModeTwinkly effectsForDevices:[self selectedDevices]];
    [self assignDefaultEffects:effects];

    self.singlePopup = [self popupWithEffects:effects option:kTwinklyEffect titleOption:kTwinklyEffectTitle];
    self.doublePopup = [self popupWithEffects:effects option:kTwinklyDoubleTapEffect titleOption:kTwinklyDoubleTapEffectTitle];

    NSView *accessory;
    if (self.refreshing) {
        accessory = [self spinner];
    } else {
        NSButton *refresh = [self buttonWithTitle:TTText(@"Refresh") action:@selector(refreshEffects:)];
        refresh.font = TTTwinklyFont(11);
        refresh.controlSize = NSControlSizeSmall;
        accessory = refresh;
    }

    NSTextField *singleLabel = [self labelWithText:TTText(@"Single tap") size:14 color:NSColor.labelColor wraps:NO];
    NSTextField *doubleLabel = [self labelWithText:TTText(@"Double tap") size:14 color:NSColor.labelColor wraps:NO];
    CGFloat labelWidth = MAX(singleLabel.fittingSize.width, doubleLabel.fittingSize.width);
    [self addView:[self rowWithLabel:singleLabel width:labelWidth control:self.singlePopup accessory:accessory] fullWidth:YES];
    [self addView:[self rowWithLabel:doubleLabel width:labelWidth control:self.doublePopup accessory:nil] fullWidth:YES];

    NSString *hint = effects.count ? TTText(@"Effects saved on your lights in the Twinkly app appear here.") :
                                     TTText(@"No effects found yet. Make sure your lights are on the network, then refresh.");
    [self addView:[self labelWithText:hint size:11 color:NSColor.secondaryLabelColor wraps:YES] fullWidth:YES];
}

- (NSStackView *)rowWithLabel:(NSTextField *)label width:(CGFloat)width control:(NSView *)control accessory:(NSView *)accessory {
    [label.widthAnchor constraintEqualToConstant:ceil(width)].active = YES;
    // Both rows reserve the accessory column so their popups line up.
    NSView *slot = [[NSView alloc] init];
    slot.translatesAutoresizingMaskIntoConstraints = NO;
    [slot.widthAnchor constraintEqualToConstant:64].active = YES;
    if (accessory) {
        accessory.translatesAutoresizingMaskIntoConstraints = NO;
        [slot addSubview:accessory];
        [NSLayoutConstraint activateConstraints:@[
            [accessory.centerYAnchor constraintEqualToAnchor:slot.centerYAnchor],
            [accessory.leadingAnchor constraintEqualToAnchor:slot.leadingAnchor],
            [accessory.trailingAnchor constraintLessThanOrEqualToAnchor:slot.trailingAnchor],
            [slot.heightAnchor constraintGreaterThanOrEqualToAnchor:accessory.heightAnchor],
        ]];
    }
    [control setContentHuggingPriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
    [control setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
    NSStackView *row = [NSStackView stackViewWithViews:@[label, control, slot]];
    row.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    row.alignment = NSLayoutAttributeCenterY;
    row.spacing = 8;
    return row;
}

- (NSString *)effectIdForOption:(NSString *)option {
    id value = [self.action optionValue:option];
    return [value isKindOfClass:[NSString class]] && [value length] ? value : nil;
}

- (void)assignDefaultEffects:(NSArray<NSDictionary *> *)effects {
    if (!effects.count) return;
    BOOL changed = NO;
    if (![self effectIdForOption:kTwinklyEffect]) {
        [self saveEffect:effects[0] option:kTwinklyEffect titleOption:kTwinklyEffectTitle];
        changed = YES;
    }
    if (![self effectIdForOption:kTwinklyDoubleTapEffect]) {
        [self saveEffect:effects[MIN(1, effects.count - 1)] option:kTwinklyDoubleTapEffect titleOption:kTwinklyDoubleTapEffectTitle];
        changed = YES;
    }
    if (changed) [self refreshButtonTitles];
}

- (void)saveEffect:(NSDictionary *)effect option:(NSString *)option titleOption:(NSString *)titleOption {
    [self.action changeActionOption:option to:effect[kTwinklyEffectId]];
    [self.action changeActionOption:titleOption to:effect[kTwinklyEffectName]];
}

- (NSPopUpButton *)popupWithEffects:(NSArray<NSDictionary *> *)effects option:(NSString *)option titleOption:(NSString *)titleOption {
    NSPopUpButton *popup = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    popup.font = TTTwinklyFont(13);
    popup.target = self;
    popup.action = @selector(didChooseEffect:);

    NSString *selectedId = [self effectIdForOption:option];
    BOOL found = NO;
    for (NSDictionary *effect in effects) {
        [popup addItemWithTitle:effect[kTwinklyEffectName]];
        popup.lastItem.representedObject = effect;
        if ([effect[kTwinklyEffectId] isEqualToString:selectedId]) {
            [popup selectItem:popup.lastItem];
            found = YES;
        }
    }

    if (selectedId && !found) {
        // Keep showing a saved choice that the selected lights no longer list.
        id title = [self.action optionValue:titleOption];
        NSDictionary *effect = @{kTwinklyEffectId: selectedId,
                                 kTwinklyEffectName: [title isKindOfClass:[NSString class]] ? title : @""};
        [popup insertItemWithTitle:[TTModeTwinklyDevice displayNameForEffect:effect] atIndex:0];
        [popup itemAtIndex:0].representedObject = effect;
        [popup selectItemAtIndex:0];
    } else if (!effects.count) {
        [popup addItemWithTitle:TTText(@"No effects found")];
        popup.enabled = NO;
    }
    return popup;
}

- (IBAction)didChooseEffect:(NSPopUpButton *)sender {
    NSDictionary *effect = sender.selectedItem.representedObject;
    if (!effect) return;
    if (sender == self.singlePopup) {
        [self saveEffect:effect option:kTwinklyEffect titleOption:kTwinklyEffectTitle];
    } else {
        [self saveEffect:effect option:kTwinklyDoubleTapEffect titleOption:kTwinklyDoubleTapEffectTitle];
    }
    [self refreshButtonTitles];
}

- (IBAction)refreshEffects:(id)sender {
    self.refreshing = YES;
    [self rebuild];

    dispatch_group_t group = dispatch_group_create();
    for (TTModeTwinklyDevice *device in [self selectedDevices]) {
        dispatch_group_enter(group);
        [device fetchEffectsWithCompletion:^(NSError *error) {
            dispatch_group_leave(group);
        }];
    }
    __weak typeof(self) weakSelf = self;
    dispatch_group_notify(group, dispatch_get_main_queue(), ^{
        weakSelf.refreshing = NO;
        [weakSelf rebuild];
    });
}

- (void)selectedDevicesDidChange {
    [self rebuild];
}

@end

#pragma mark - Sleep options

@interface TTModeTwinklySleepOptions ()

@property (nonatomic, strong) NSSlider *singleSlider;
@property (nonatomic, strong) NSSlider *doubleSlider;
@property (nonatomic, strong) NSTextField *singleDurationLabel;
@property (nonatomic, strong) NSTextField *doubleDurationLabel;

@end

@implementation TTModeTwinklySleepOptions

- (void)buildActionContent {
    self.singleSlider = [self sliderForOption:kTwinklyDuration];
    self.doubleSlider = [self sliderForOption:kTwinklyDoubleTapDuration];
    self.singleDurationLabel = [self labelWithText:@"" size:12 color:NSColor.secondaryLabelColor wraps:NO];
    self.doubleDurationLabel = [self labelWithText:@"" size:12 color:NSColor.secondaryLabelColor wraps:NO];
    [self updateDurationLabels];

    NSTextField *singleLabel = [self labelWithText:TTText(@"Single tap") size:14 color:NSColor.labelColor wraps:NO];
    NSTextField *doubleLabel = [self labelWithText:TTText(@"Double tap") size:14 color:NSColor.labelColor wraps:NO];
    CGFloat labelWidth = ceil(MAX(singleLabel.fittingSize.width, doubleLabel.fittingSize.width));
    [self addView:[self rowWithLabel:singleLabel width:labelWidth slider:self.singleSlider duration:self.singleDurationLabel] fullWidth:YES];
    [self addView:[self rowWithLabel:doubleLabel width:labelWidth slider:self.doubleSlider duration:self.doubleDurationLabel] fullWidth:YES];
}

- (NSSlider *)sliderForOption:(NSString *)option {
    NSSlider *slider = [NSSlider sliderWithValue:[[self.action optionValue:option] integerValue]
                                        minValue:0 maxValue:120 target:self action:@selector(didChangeDuration:)];
    slider.numberOfTickMarks = 7;
    slider.continuous = YES;
    [slider setContentHuggingPriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
    return slider;
}

- (NSStackView *)rowWithLabel:(NSTextField *)label width:(CGFloat)width slider:(NSSlider *)slider duration:(NSTextField *)duration {
    [label.widthAnchor constraintEqualToConstant:width].active = YES;
    [duration.widthAnchor constraintEqualToConstant:80].active = YES;
    NSStackView *row = [NSStackView stackViewWithViews:@[label, slider, duration]];
    row.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    row.alignment = NSLayoutAttributeCenterY;
    row.spacing = 8;
    return row;
}

- (NSString *)durationString:(NSInteger)duration {
    if (duration == 0) return TTText(@"Immediate");
    if (duration == 1) return TTText(@"1 second");
    if (duration < 60) return [NSString stringWithFormat:TTText(@"%@ seconds"), @(duration)];
    if (duration < 60 * 2) return TTText(@"1 minute");
    return [NSString stringWithFormat:TTText(@"%@ minutes"), @(duration / 60)];
}

- (void)updateDurationLabels {
    self.singleDurationLabel.stringValue = [self durationString:self.singleSlider.integerValue];
    self.doubleDurationLabel.stringValue = [self durationString:self.doubleSlider.integerValue];
}

- (IBAction)didChangeDuration:(NSSlider *)sender {
    NSString *option = sender == self.singleSlider ? kTwinklyDuration : kTwinklyDoubleTapDuration;
    [self.action changeActionOption:option to:@(sender.integerValue)];
    [self updateDurationLabels];
}

@end
