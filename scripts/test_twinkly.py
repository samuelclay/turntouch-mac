#!/usr/bin/env python3
"""Compile the real Twinkly mode and client and test them against loopback Twinkly fixtures.

Each fixture implements the parts of the Twinkly local API (http://<ip>/xled/v1) that
Turn Touch uses, including the one-token-at-a-time login. The harness drives the real
TTModeTwinkly, TTModeTwinklyDevice and TTModeTwinklyDiscovery sources, with small stubs
for the app's TTMode/TTAction classes, and the fixtures record every request.

With --live, the harness also runs discovery on the local network and only reads from
any real lights it finds (gestalt and current state); it never changes them.
"""
import argparse
import json
import pathlib
import subprocess
import sys
import tempfile
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

ROOT = pathlib.Path(__file__).resolve().parents[1]
TWINKLY = ROOT / 'Turn Touch Mac/Modes/Twinkly'

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--live', action='store_true', help='Also discover real lights and read their state')
args = parser.parse_args()

records = []
records_lock = threading.Lock()
current_step = ['setup']


class Light:
    def __init__(self, name, mac, movies, mode='movie', brightness=(True, 80), effects=5, playlist=None):
        self.name = name
        self.mac = mac
        self.movies = movies
        self.mode = mode
        self.brightness_enabled, self.brightness = brightness
        self.effects = effects
        self.playlist = playlist or []
        self.current_movie = 0
        self.current_effect = 0
        self.token = None
        self.logins = 0
        self.group = None  # (uid, "master" | "slave")


class Fixture(BaseHTTPRequestHandler):
    light = None

    def log_message(self, *args):
        pass

    def reply(self, status, payload=None, raw=None):
        body = raw if raw is not None else json.dumps(payload).encode()
        self.send_response(status)
        self.send_header('Content-Type', 'application/json')
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def ok(self, extra=None):
        payload = dict(extra or {})
        payload['code'] = 1000
        self.reply(200, payload)

    def record(self, body):
        with records_lock:
            records.append({'step': current_step[0], 'light': self.light.name, 'method': self.command,
                            'path': self.path, 'body': body})

    def handle_request(self):
        light = self.light
        length = int(self.headers.get('Content-Length') or 0)
        raw = self.rfile.read(length) if length else b''
        body = json.loads(raw) if raw else None
        path = self.path.removeprefix('/xled/v1/')
        self.record(body)

        if path == 'gestalt':
            return self.ok({'product_name': 'Twinkly', 'device_name': light.name, 'mac': light.mac,
                            'hw_id': light.mac[-6:].replace(':', ''), 'number_of_led': 100,
                            'product_code': 'TWKFIXTURE', 'uuid': 'UUID-' + light.mac})
        if path == 'login':
            assert len(body['challenge']) == 44, body
            light.logins += 1
            # A new login invalidates the previous token, as on real lights.
            light.token = f'token-{light.logins}'
            return self.ok({'authentication_token': light.token, 'authentication_token_expires_in': 14400,
                            'challenge-response': 'fixture-response'})
        if self.headers.get('X-Auth-Token') != light.token:
            return self.reply(401, raw=b'Invalid Token')
        if path == 'verify':
            assert body == {'challenge-response': 'fixture-response'}, body
            return self.ok()

        no_dimming = path == 'led/out/brightness' and body == {'mode': 'disabled'}
        if self.command == 'POST' and light.mode == 'off' and not no_dimming and path in ('led/out/brightness', 'led/effects/current', 'movies/current'):
            # Real lights switch on when their brightness or effect is written while off.
            light.mode = 'movie' if light.movies else 'effect'
        if path == 'led/mode':
            if self.command == 'GET':
                extra = {'mode': light.mode}
                if light.mode == 'movie' and light.movies:
                    movie = light.movies[light.current_movie]
                    extra.update({'id': light.current_movie, 'unique_id': movie[0], 'name': movie[1]})
                return self.ok(extra)
            if body['mode'] in ('movie', 'playlist') and not (light.movies if body['mode'] == 'movie' else light.playlist):
                return self.reply(200, {'code': 1104})
            light.mode = body['mode']
            return self.ok({'mode': light.mode})
        if path == 'led/out/brightness':
            if self.command == 'GET':
                return self.ok({'value': light.brightness, 'mode': 'enabled' if light.brightness_enabled else 'disabled'})
            if no_dimming:
                # Verified on firmware 2.11: this keeps an off light off.
                light.brightness_enabled = False
                return self.ok()
            assert body['mode'] == 'enabled' and body['type'] == 'A', body
            light.brightness_enabled, light.brightness = True, body['value']
            return self.ok()
        if path == 'summary':
            group = {'mode': 'none'} if not light.group else {'mode': light.group[1], 'uid': light.group[0], 'offset': 0, 'size': 300}
            return self.ok({'led_mode': {'mode': light.mode}, 'group': group})
        if path == 'movies':
            return self.ok({'movies': [{'id': index, 'unique_id': uid, 'name': name, 'descriptor_type': 'rgb_raw',
                                        'leds_per_frame': 100, 'frames_number': 10, 'fps': 25}
                                       for index, (uid, name) in enumerate(light.movies)],
                            'available_frames': 100, 'max_capacity': 200})
        if path == 'movies/current':
            if self.command == 'GET':
                return self.ok({'id': light.current_movie})
            assert 0 <= body['id'] < len(light.movies), body
            light.current_movie = body['id']
            return self.ok()
        if path == 'playlist':
            return self.ok({'unique_id': 'P1', 'name': 'Evening' if light.playlist else '',
                            'entries': [{'id': i, 'unique_id': uid, 'duration': 30} for i, uid in enumerate(light.playlist)]})
        if path == 'led/effects':
            return self.ok({'effects_number': light.effects,
                            'unique_ids': [f'00000000-0000-0000-0000-{i + 1:012d}' for i in range(light.effects)]})
        if path == 'led/effects/current':
            if self.command == 'GET':
                return self.ok({'preset_id': light.current_effect})
            assert 0 <= body['effect_id'] < light.effects, body
            light.current_effect = body['effect_id']
            return self.ok()
        return self.reply(404, {'code': 1104})

    do_GET = handle_request
    do_POST = handle_request


lights = {
    'A': Light('Fixture A', 'aa:00:00:00:00:0a', [('M1', 'Miaka'), ('M2', 'Snow')], mode='movie', brightness=(True, 80)),
    'B': Light('Fixture B', 'aa:00:00:00:00:0b', [('M1', 'Miaka')], mode='off', brightness=(False, 100)),
    'C': Light('Fixture C', 'aa:00:00:00:00:0c', [], mode='off', brightness=(True, 50)),
}
servers = {}
for key, light in lights.items():
    handler = type(f'Fixture{key}', (Fixture,), {'light': light})
    server = ThreadingHTTPServer(('127.0.0.1', 0), handler)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    servers[key] = server
addresses = {key: f'127.0.0.1:{server.server_address[1]}' for key, server in servers.items()}


# Control server: the harness announces each step and changes fixture state between steps.
class Control(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers.get('Content-Length') or 0)) or b'{}')
        if 'step' in body:
            current_step[0] = body['step']
        for key, changes in body.get('lights', {}).items():
            for attribute, value in changes.items():
                setattr(lights[key], attribute, value)
        state = {key: {'mode': l.mode, 'brightness': l.brightness, 'brightness_enabled': l.brightness_enabled,
                       'movie': l.current_movie, 'effect': l.current_effect, 'logins': l.logins}
                 for key, l in lights.items()}
        payload = json.dumps(state).encode()
        self.send_response(200)
        self.send_header('Content-Length', str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)


control = ThreadingHTTPServer(('127.0.0.1', 0), Control)
threading.Thread(target=control.serve_forever, daemon=True).start()

STUBS = r'''
#import <Cocoa/Cocoa.h>
typedef enum { NO_DIRECTION = 0, NORTH = 1, EAST = 2, WEST = 3, SOUTH = 4 } TTModeDirection;
typedef enum { BUTTON_MOMENT_OFF = 0, BUTTON_MOMENT_PRESSDOWN = 1, BUTTON_MOMENT_PRESSUP = 2, BUTTON_MOMENT_DOUBLE = 3 } TTButtonMoment;
static inline NSString *TTText(NSString *source) { return source; }
@class TTMode;
@interface TTAction : NSObject
@property (nonatomic) TTMode *mode;
@property (nonatomic) TTModeDirection direction;
@property (nonatomic) NSString *actionName;
@property (nonatomic) NSString *batchActionKey;
- (id)initWithActionName:(NSString *)actionName direction:(TTModeDirection)direction;
- (id)optionValue:(NSString *)optionName;
- (id)optionValue:(NSString *)optionName inDirection:(TTModeDirection)direction;
- (void)changeActionOption:(NSString *)optionName to:(id)optionValue;
@end
@interface TTMode : NSObject
@property (nonatomic) TTModeDirection modeDirection;
@property (nonatomic) TTAction *action;
- (NSString *)actionNameInDirection:(TTModeDirection)direction;
- (NSString *)titleInDirection:(TTModeDirection)direction buttonMoment:(TTButtonMoment)buttonMoment;
@end
'''

HARNESS = r'''
#import "TTModeTwinkly.h"
#import "TTModeTwinklyDiscovery.h"

NSMutableDictionary *TestOptions;  // "<action>:<direction>:<option>" -> value
NSMutableDictionary *TestActions;  // direction -> action name

@implementation TTAction
- (id)initWithActionName:(NSString *)actionName direction:(TTModeDirection)direction {
    if ((self = [super init])) { _actionName = actionName; _direction = direction; }
    return self;
}
- (id)optionValue:(NSString *)name { return [self optionValue:name inDirection:self.direction]; }
- (id)optionValue:(NSString *)name inDirection:(TTModeDirection)direction {
    id value = TestOptions[[NSString stringWithFormat:@"%@:%d:%@", self.actionName, direction, name]];
    if (value) return value;
    NSDictionary *defaults = [NSDictionary dictionaryWithContentsOfFile:@"TWINKLY_PLIST"];
    return defaults[[NSString stringWithFormat:@"%@:%@", self.actionName, name]];
}
- (void)changeActionOption:(NSString *)name to:(id)value {
    TestOptions[[NSString stringWithFormat:@"%@:%d:%@", self.actionName, self.direction, name]] = value;
}
@end

@implementation TTMode
- (NSString *)actionNameInDirection:(TTModeDirection)direction { return TestActions[@(direction)]; }
- (NSString *)titleInDirection:(TTModeDirection)direction buttonMoment:(TTButtonMoment)moment {
    NSString *name = [self actionNameInDirection:direction];
    NSString *prefix = moment == BUTTON_MOMENT_DOUBLE ? @"doubleTitle" : @"title";
    SEL selector = NSSelectorFromString([prefix stringByAppendingString:name]);
    if (![self respondsToSelector:selector]) selector = NSSelectorFromString([@"title" stringByAppendingString:name]);
    NSString *(*func)(id, SEL) = (void *)[self methodForSelector:selector];
    return func(self, selector);
}
@end

@interface TTModeTwinkly (Testing)
+ (void)mergeDevices:(NSArray<TTModeTwinklyDevice *> *)found;
+ (void)mergeDevices:(NSArray<TTModeTwinklyDevice *> *)found addingNew:(BOOL)addNew;
@end

static NSString *ControlURL;
static NSDictionary *Control(NSDictionary *body) {
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:ControlURL]];
    request.HTTPMethod = @"POST";
    request.HTTPBody = [NSJSONSerialization dataWithJSONObject:body options:0 error:nil];
    __block NSDictionary *state = nil;
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    [[[NSURLSession sharedSession] dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *r, NSError *e) {
        state = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        dispatch_semaphore_signal(done);
    }] resume];
    dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
    return state;
}
static void Step(NSString *name) { Control(@{@"step": name}); printf("STEP %s\n", name.UTF8String); }
static void Spin(NSTimeInterval seconds) {
    [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:seconds]];
}
static void Wait(void (^start)(TTTwinklyCompletion done)) {
    __block BOOL finished = NO;
    start(^(NSError *error) {
        if (error) printf("  completion error: %s\n", error.localizedDescription.UTF8String);
        finished = YES;
    });
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:15];
    while (!finished && [deadline timeIntervalSinceNow] > 0) Spin(0.02);
    if (!finished) { printf("TIMEOUT\n"); exit(2); }
}
static void Expect(BOOL condition, NSString *message) {
    printf("%s %s\n", condition ? "ok  " : "FAIL", message.UTF8String);
    if (!condition) exit(1);
}
static NSString *Json(id object) {
    return [[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:object options:NSJSONWritingSortedKeys error:nil] encoding:NSUTF8StringEncoding];
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        ControlURL = [NSString stringWithUTF8String:argv[1]];
        NSDictionary *addresses = [NSJSONSerialization JSONObjectWithData:[[NSString stringWithUTF8String:argv[2]] dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
        BOOL live = argc > 3 && !strcmp(argv[3], "--live");
        TestOptions = [NSMutableDictionary dictionary];
        TestActions = [NSMutableDictionary dictionary];
        for (NSString *key in @[@"TT:twinkly:devices", @"TT:twinkly:groups", @"TT:twinkly:groupNames"]) {
            [[NSUserDefaults standardUserDefaults] removeObjectForKey:key];
        }

        // Gestalt identifies each fixture; nothing else is reachable on these ports.
        Step(@"gestalt");
        NSMutableDictionary<NSString *, TTModeTwinklyDevice *> *fixtures = [NSMutableDictionary dictionary];
        for (NSString *key in @[@"A", @"B", @"C"]) {
            Wait(^(TTTwinklyCompletion done) {
                [TTModeTwinklyDevice fetchGestaltAtAddress:addresses[key] timeout:2 completion:^(NSDictionary *gestalt, NSError *error) {
                    fixtures[key] = [TTModeTwinklyDevice deviceWithGestalt:gestalt ipAddress:addresses[key]];
                    done(error);
                }];
            });
        }
        Expect([fixtures[@"A"].identifier isEqualToString:@"aa:00:00:00:00:0a"] && [fixtures[@"B"].name isEqualToString:@"Fixture B"],
               @"gestalt describes each light by MAC address and name");
        [TTModeTwinkly mergeDevices:@[fixtures[@"C"], fixtures[@"A"], fixtures[@"B"]]];
        NSArray *saved = [[NSUserDefaults standardUserDefaults] arrayForKey:@"TT:twinkly:devices"];
        Expect(saved == nil, @"merging alone does not save");
        [TTModeTwinkly storeDevices];
        saved = [[NSUserDefaults standardUserDefaults] arrayForKey:@"TT:twinkly:devices"];
        Expect(saved.count == 3 && [[saved valueForKey:@"name"] isEqual:(@[@"Fixture A", @"Fixture B", @"Fixture C"])],
               @"lights are saved sorted by name");
        TTModeTwinklyDevice *a = fixtures[@"A"], *b = fixtures[@"B"], *c = fixtures[@"C"];

        // Looking for a light that stopped responding follows it to a new address but adds nothing.
        TTModeTwinklyDevice *moved = [TTModeTwinklyDevice deviceWithDictionary:@{@"id": a.identifier, @"ip": @"127.0.0.1:1", @"name": @"Fixture A"}];
        TTModeTwinklyDevice *stranger = [TTModeTwinklyDevice deviceWithDictionary:@{@"id": @"ff:ff:ff:ff:ff:ff", @"ip": @"192.0.2.1", @"name": @"Neighbor"}];
        NSString *address = a.ipAddress;
        [TTModeTwinkly mergeDevices:@[moved, stranger] addingNew:NO];
        Expect([a.ipAddress isEqualToString:@"127.0.0.1:1"] && [TTModeTwinkly devices].count == 3,
               @"rediscovery updates a saved light's address and adds no new lights");
        a.ipAddress = address;

        Step(@"refresh");
        Wait(^(TTTwinklyCompletion done) { [a refreshStateWithCompletion:done]; });
        Wait(^(TTTwinklyCompletion done) { [b refreshStateWithCompletion:done]; });
        Expect([a.ledMode isEqualToString:@"movie"] && a.brightness == 80 && [a.currentEffectName isEqualToString:@"Miaka"],
               @"state: mode, brightness, and movie name");
        Expect(b.brightness == 100 && ![b isOn], @"a disabled brightness filter means full brightness");

        Step(@"token-rotation");
        Control(@{@"lights": @{@"A": @{@"token": @"someone-else"}}});
        Wait(^(TTTwinklyCompletion done) { [a refreshStateWithCompletion:done]; });
        Expect(a.reachable && a.stateKnown, @"a 401 after another app logs in triggers one new login");

        Step(@"concurrent-login");
        Control(@{@"lights": @{@"A": @{@"token": @"someone-else"}}});
        __block NSInteger finished = 0;
        for (int i = 0; i < 3; i++) [a refreshStateWithCompletion:^(NSError *e) { finished++; }];
        while (finished < 3) Spin(0.02);

        Step(@"effects");
        Wait(^(TTTwinklyCompletion done) { [a fetchEffectsWithCompletion:done]; });
        Wait(^(TTTwinklyCompletion done) { [b fetchEffectsWithCompletion:done]; });
        Wait(^(TTTwinklyCompletion done) { [c fetchEffectsWithCompletion:done]; });
        NSArray *names = [[TTModeTwinkly effectsForDevices:@[a, b, c]] valueForKey:@"name"];
        printf("  effects: %s\n", Json(names).UTF8String);
        Expect([names isEqual:(@[@"Miaka", @"Snow", @"Built-in effect 1", @"Built-in effect 2", @"Built-in effect 3", @"Built-in effect 4", @"Built-in effect 5"])],
               @"effects: saved movies by name, then built-in effects, deduplicated");
        TTModeTwinklyDevice *reloaded = [TTModeTwinklyDevice deviceWithDictionary:[a dictionary]];
        Expect(reloaded.effects.count == 7, @"effects, including unnamed built-ins, survive saving");

        TTModeTwinkly *mode = [[TTModeTwinkly alloc] init];
        mode.modeDirection = NORTH;
        void (^run)(NSString *, NSString *, TTModeDirection) = ^(NSString *action, NSString *prefix, TTModeDirection direction) {
            // Actions target every saved light, so never run one if a real light got saved.
            for (TTModeTwinklyDevice *device in [TTModeTwinkly devices]) {
                if (![device.ipAddress hasPrefix:@"127.0.0.1:"]) { printf("ABORT: real light %s saved\n", device.ipAddress.UTF8String); exit(3); }
            }
            TestActions[@(direction)] = action;
            mode.action = [[TTAction alloc] initWithActionName:action direction:direction];
            SEL selector = NSSelectorFromString([prefix stringByAppendingString:action]);
            void (*func)(id, SEL) = (void *)[mode methodForSelector:selector];
            func(mode, selector);
            mode.action = nil;
            Spin(1.0);
        };

        Step(@"toggle-off");
        run(@"TTModeTwinklyToggle", @"run", NORTH);
        NSDictionary *state = Control(@{});
        Expect([state[@"A"][@"mode"] isEqual:@"off"] && [state[@"B"][@"mode"] isEqual:@"off"] && [state[@"C"][@"mode"] isEqual:@"off"],
               @"toggle: one light on turns every light off");
        Expect([a.lastOnMode isEqualToString:@"movie"], @"turning off remembers the mode to restore");

        Step(@"toggle-on");
        run(@"TTModeTwinklyToggle", @"run", NORTH);
        state = Control(@{});
        Expect([state[@"A"][@"mode"] isEqual:@"movie"] && [state[@"B"][@"mode"] isEqual:@"movie"] && [state[@"C"][@"mode"] isEqual:@"effect"],
               @"toggle on: restore the movie, or a built-in effect when no movie is saved");

        Step(@"selection");
        TestOptions[@"TTModeTwinklyTurnOff:1:twinklyDevices"] = @[b.identifier];
        run(@"TTModeTwinklyTurnOff", @"run", NORTH);
        state = Control(@{});
        Expect([state[@"B"][@"mode"] isEqual:@"off"] && [state[@"A"][@"mode"] isEqual:@"movie"], @"a selection limits which lights an action controls");
        TestOptions[@"TTModeTwinklyTurnOff:1:twinklyDevices"] = @[@"forgotten-light"];
        Expect([TTModeTwinkly devicesForSelection:@[@"forgotten-light"]].count == 3, @"a selection naming no saved light controls every light");

        Step(@"effect-movie");
        TestOptions[@"TTModeTwinklyEffect:2:twinklyEffect"] = @"movie:M2";
        TestOptions[@"TTModeTwinklyEffect:2:twinklyEffectTitle"] = @"Snow";
        run(@"TTModeTwinklyEffect", @"run", EAST);
        state = Control(@{});
        Expect([state[@"A"][@"movie"] isEqual:@1] && [state[@"A"][@"mode"] isEqual:@"movie"], @"effect: select the saved movie by unique id, then movie mode");
        Expect([state[@"B"][@"mode"] isEqual:@"off"], @"effect: a light without that movie is left alone");
        TestActions[@(EAST)] = @"TTModeTwinklyEffect";
        Expect([[mode titleInDirection:EAST buttonMoment:BUTTON_MOMENT_PRESSUP] isEqualToString:@"Snow"], @"the button title is the effect name");

        Step(@"effect-builtin");
        TestOptions[@"TTModeTwinklyEffect:2:doubleTapTwinklyEffect"] = @"effect:3";
        TestOptions[@"TTModeTwinklyEffect:2:doubleTapTwinklyEffectTitle"] = @"";
        run(@"TTModeTwinklyEffect", @"doubleRun", EAST);
        state = Control(@{});
        Expect([state[@"A"][@"effect"] isEqual:@3] && [state[@"A"][@"mode"] isEqual:@"effect"] && [state[@"C"][@"mode"] isEqual:@"effect"],
               @"double tap: built-in effect 4 on every light");
        Expect([[mode titleInDirection:EAST buttonMoment:BUTTON_MOMENT_DOUBLE] isEqualToString:@"Built-in effect 4"], @"double-tap title names the built-in effect");

        Step(@"effect-default");
        run(@"TTModeTwinklyEffect", @"run", WEST);
        state = Control(@{});
        Expect([state[@"A"][@"movie"] isEqual:@0] && [state[@"A"][@"mode"] isEqual:@"movie"], @"an effect button with nothing chosen plays the first effect");

        Step(@"dim-to-off");
        Control(@{@"lights": @{@"A": @{@"brightness": @10}}});
        Wait(^(TTTwinklyCompletion done) { [a adjustBrightnessBy:-10 completion:done]; });
        state = Control(@{});
        Expect([state[@"A"][@"mode"] isEqual:@"off"] && [state[@"A"][@"brightness"] isEqual:@10], @"dimming past the lowest step turns the light off at that step");

        Step(@"lower-while-off");
        Wait(^(TTTwinklyCompletion done) { [a adjustBrightnessBy:-10 completion:done]; });
        state = Control(@{});
        Expect([state[@"A"][@"mode"] isEqual:@"off"], @"lowering an off light leaves it off");

        Step(@"on-after-dim");
        Wait(^(TTTwinklyCompletion done) { [a turnOnWithCompletion:done]; });
        state = Control(@{});
        Expect([state[@"A"][@"mode"] isEqual:@"movie"] && [state[@"A"][@"brightness"] isEqual:@10], @"turning on after dimming off returns at the lowest step and effect");

        Step(@"raise-from-off");
        Control(@{@"lights": @{@"A": @{@"mode": @"off", @"brightness": @50}}});
        Wait(^(TTTwinklyCompletion done) { [a adjustBrightnessBy:10 completion:done]; });
        state = Control(@{});
        Expect([state[@"A"][@"mode"] isEqual:@"movie"] && [state[@"A"][@"brightness"] isEqual:@60], @"raising brightness turns an off light on with its effect");

        Step(@"fade");
        Control(@{@"lights": @{@"A": @{@"mode": @"movie", @"brightness": @20}}});
        Wait(^(TTTwinklyCompletion done) { [a fadeOutOverDuration:2 completion:done]; });
        Spin(0.5);
        state = Control(@{});
        Expect([state[@"A"][@"mode"] isEqual:@"off"] && [state[@"A"][@"brightness_enabled"] isEqual:@NO],
               @"sleep fades out, turns off, and leaves the light at full brightness for next time");

        Step(@"on-after-sleep");
        Wait(^(TTTwinklyCompletion done) { [a turnOnWithCompletion:done]; });
        state = Control(@{});
        Expect([state[@"A"][@"mode"] isEqual:@"movie"] && [state[@"A"][@"brightness_enabled"] isEqual:@NO], @"turning on after Sleep is at full brightness");

        Step(@"sleep-b");
        Control(@{@"lights": @{@"B": @{@"mode": @"movie", @"brightness": @30, @"brightness_enabled": @YES}}});
        Wait(^(TTTwinklyCompletion done) { [b fadeOutOverDuration:1 completion:done]; });
        Step(@"effect-missing-after-sleep");
        Wait(^(TTTwinklyCompletion done) { [b playEffect:@{@"id": @"movie:M2", @"name": @"Snow"} completion:done]; });
        state = Control(@{});
        Expect([state[@"B"][@"mode"] isEqual:@"off"], @"an effect a sleeping light lacks leaves it off");

        Step(@"fade-interrupted");
        Control(@{@"lights": @{@"A": @{@"mode": @"movie", @"brightness": @40, @"brightness_enabled": @YES}}});
        [a fadeOutOverDuration:4 completion:nil];
        Spin(1.2);
        Wait(^(TTTwinklyCompletion done) { [a turnOnWithCompletion:done]; });
        state = Control(@{});
        Expect([state[@"A"][@"mode"] isEqual:@"movie"] && [state[@"A"][@"brightness"] isEqual:@40], @"turning on during sleep cancels the fade and restores brightness");

        Step(@"off-during-sleep");
        Control(@{@"lights": @{@"A": @{@"mode": @"movie", @"brightness": @40, @"brightness_enabled": @YES}}});
        [a fadeOutOverDuration:4 completion:nil];
        Spin(1.2);
        Wait(^(TTTwinklyCompletion done) { [a turnOffWithCompletion:done]; });
        state = Control(@{});
        Expect([state[@"A"][@"mode"] isEqual:@"off"] && [state[@"A"][@"brightness_enabled"] isEqual:@NO],
               @"turning off during sleep finishes it at full brightness for next time");

        Step(@"fade-restarted");
        Control(@{@"lights": @{@"A": @{@"mode": @"movie", @"brightness": @60, @"brightness_enabled": @YES}}});
        [a fadeOutOverDuration:4 completion:nil];
        Spin(1.2);
        Wait(^(TTTwinklyCompletion done) { [a fadeOutOverDuration:0 completion:done]; });
        state = Control(@{});
        Expect([state[@"A"][@"mode"] isEqual:@"off"] && [state[@"A"][@"brightness_enabled"] isEqual:@NO], @"sleeping again mid-fade turns off at full brightness");
        Wait(^(TTTwinklyCompletion done) { [a turnOnWithCompletion:done]; });

        Step(@"sleep-then-on");
        Control(@{@"lights": @{@"A": @{@"mode": @"movie", @"brightness": @50, @"brightness_enabled": @YES}}});
        __block BOOL sleepDone = NO;
        [a fadeOutOverDuration:2 completion:^(NSError *error) { sleepDone = YES; }];
        Wait(^(TTTwinklyCompletion done) { [a turnOnWithCompletion:done]; });
        while (!sleepDone) Spin(0.02);
        Spin(1.0);
        state = Control(@{});
        Expect([state[@"A"][@"mode"] isEqual:@"movie"] && [state[@"A"][@"brightness"] isEqual:@50], @"turning on while Sleep reads the light's state stops the Sleep");

        Step(@"sleep-immediate");
        TestOptions[@"TTModeTwinklySleep:4:twinklyDuration"] = @0;
        run(@"TTModeTwinklySleep", @"run", SOUTH);
        state = Control(@{});
        Expect([state[@"A"][@"mode"] isEqual:@"off"], @"an immediate sleep turns the light off");

        Step(@"groups");
        Control(@{@"lights": @{@"A": @{@"group": @[@"G1", @"master"]}, @"B": @{@"group": @[@"G1", @"slave"]}}});
        for (TTModeTwinklyDevice *device in @[a, b, c]) {
            Wait(^(TTTwinklyCompletion done) { [device fetchDetailsWithCompletion:done]; });
        }
        NSArray *groups = [TTModeTwinkly groups];
        Expect(groups.count == 1 && [groups[0][@"id"] isEqualToString:@"twinkly:G1"] && [groups[0][@"name"] isEqualToString:@"Fixture A + Fixture B"],
               @"lights synced in the Twinkly app form a group named after its lights");
        [TTModeTwinkly saveGroupNamed:@"Porch" lights:@[] groupId:@"twinkly:G1"];
        Expect([[TTModeTwinkly groups][0][@"name"] isEqualToString:@"Porch"], @"a Twinkly group can be renamed");
        [TTModeTwinkly saveGroupNamed:@"Corner" lights:@[a.identifier, c.identifier] groupId:nil];
        groups = [TTModeTwinkly groups];
        NSDictionary *corner = groups.lastObject;
        Expect(groups.count == 2 && [corner[@"name"] isEqualToString:@"Corner"] && [corner[@"id"] hasPrefix:@"group:"],
               @"groups can also be made in Turn Touch");
        Expect([[[TTModeTwinkly devicesForSelection:@[@"twinkly:G1", c.identifier]] valueForKey:@"identifier"]
                isEqual:(@[a.identifier, b.identifier, c.identifier])], @"a selection combines groups and lights");
        Control(@{@"lights": @{@"A": @{@"mode": @"off"}, @"B": @{@"mode": @"off"}, @"C": @{@"mode": @"off"}}});
        TestOptions[@"TTModeTwinklyTurnOn:1:twinklyDevices"] = @[corner[@"id"]];
        run(@"TTModeTwinklyTurnOn", @"run", NORTH);
        state = Control(@{});
        Expect(![state[@"A"][@"mode"] isEqual:@"off"] && [state[@"B"][@"mode"] isEqual:@"off"] && ![state[@"C"][@"mode"] isEqual:@"off"],
               @"an action for a group controls only its lights");
        [TTModeTwinkly deleteGroup:corner];
        Expect([TTModeTwinkly groups].count == 1, @"a Turn Touch group can be deleted");
        [TTModeTwinkly deleteGroup:[TTModeTwinkly groups][0]];
        Expect([TTModeTwinkly groups].count == 1, @"a Twinkly group stays until it is changed in the Twinkly app");

        Step(@"next-effect");
        Control(@{@"lights": @{@"A": @{@"mode": @"movie", @"current_movie": @0}}});
        TestOptions[@"TTModeTwinklyNextEffect:1:twinklyDevices"] = @[a.identifier];
        run(@"TTModeTwinklyNextEffect", @"run", NORTH);
        state = Control(@{});
        Expect([state[@"A"][@"mode"] isEqual:@"movie"] && [state[@"A"][@"movie"] isEqual:@1], @"next effect moves from the first movie to the second");
        run(@"TTModeTwinklyNextEffect", @"run", NORTH);
        state = Control(@{});
        Expect([state[@"A"][@"mode"] isEqual:@"effect"] && [state[@"A"][@"effect"] isEqual:@0], @"after the movies come the built-in effects");
        run(@"TTModeTwinklyNextEffect", @"doubleRun", NORTH);
        state = Control(@{});
        Expect([state[@"A"][@"mode"] isEqual:@"movie"] && [state[@"A"][@"movie"] isEqual:@1], @"double tap goes back an effect");
        Control(@{@"lights": @{@"A": @{@"mode": @"effect", @"current_effect": @4}}});
        run(@"TTModeTwinklyNextEffect", @"run", NORTH);
        state = Control(@{});
        Expect([state[@"A"][@"mode"] isEqual:@"movie"] && [state[@"A"][@"movie"] isEqual:@0], @"next effect wraps around to the first");

        if (live) {
            Step(@"live-discovery");
            __block NSArray<TTModeTwinklyDevice *> *found = nil;
            Wait(^(TTTwinklyCompletion done) {
                [TTModeTwinklyDiscovery discoverWithKnownAddresses:@[] completion:^(NSArray<TTModeTwinklyDevice *> *devices) {
                    found = devices;
                    done(nil);
                }];
            });
            printf("  found %lu real light(s)\n", (unsigned long)found.count);
            for (TTModeTwinklyDevice *device in found) {
                Wait(^(TTTwinklyCompletion done) {
                    [device refreshStateWithCompletion:^(NSError *error) {
                        if (error) { done(error); return; }
                        [device fetchEffectsWithCompletion:done];
                    }];
                });
                printf("  %s at %s: %s, %ld%%, %s; effects %s\n", device.name.UTF8String, device.ipAddress.UTF8String,
                       device.ledMode.UTF8String, (long)device.brightness, (device.currentEffectName ?: @"-").UTF8String,
                       Json([[TTModeTwinkly effectsForDevices:@[device]] valueForKey:@"name"]).UTF8String);
            }
        }
        for (NSString *key in @[@"TT:twinkly:devices", @"TT:twinkly:groups", @"TT:twinkly:groupNames"]) {
            [[NSUserDefaults standardUserDefaults] removeObjectForKey:key];
        }
        printf("DONE\n");
    }
    return 0;
}
'''

with tempfile.TemporaryDirectory(prefix='turntouch-twinkly-tests-') as tmp:
    tmp = pathlib.Path(tmp)
    (tmp / 'TTMode.h').write_text(STUBS)
    (tmp / 'harness.m').write_text(HARNESS.replace('TWINKLY_PLIST', str(TWINKLY / 'TTModeTwinkly.plist')))
    binary = tmp / 'twinkly-tests'
    sources = [TWINKLY / 'TTModeTwinkly.m', TWINKLY / 'TTModeTwinklyDevice.m', TWINKLY / 'TTModeTwinklyDiscovery.m']
    subprocess.run(['xcrun', 'clang', '-fobjc-arc', '-fmodules', '-Wall', '-Werror', '-Wno-unused-function',
                    '-framework', 'Foundation', '-framework', 'Cocoa',
                    '-I', str(tmp), '-I', str(TWINKLY), *map(str, sources), str(tmp / 'harness.m'), '-o', str(binary)],
                   check=True)
    command = [str(binary), f'http://127.0.0.1:{control.server_address[1]}/', json.dumps(addresses)]
    if args.live:
        command.append('--live')
    result = subprocess.run(command, capture_output=True, text=True, timeout=180)
    print(result.stdout)
    if result.returncode != 0 or 'DONE' not in result.stdout:
        print(result.stderr[-3000:])
        sys.exit('Twinkly harness failed')


def requests(step, light=None):
    return [(r['method'], r['path'].removeprefix('/xled/v1/'), r['body'])
            for r in records if r['step'] == step and (light is None or r['light'] == lights[light].name)]


def writes(step, light):
    return [(path, body) for method, path, body in requests(step, light) if method == 'POST' and path not in ('login', 'verify')]


failures = []


def check(condition, message, detail=None):
    print(('ok   ' if condition else 'FAIL ') + message)
    if not condition:
        failures.append(message)
        if detail is not None:
            print('     ', detail)


check(requests('gestalt', 'A') == [('GET', 'gestalt', None)], 'discovery reads gestalt without logging in')
refresh = requests('refresh', 'A')
check([path for _, path, _ in refresh][:4] == ['login', 'verify', 'led/mode', 'led/out/brightness'],
      'first request logs in, verifies, then reads state', refresh)
rotation = [path for _, path, _ in requests('token-rotation', 'A')]
check(rotation == ['led/mode', 'login', 'verify', 'led/mode', 'led/out/brightness'],
      'an invalidated token is replaced once, then the request is retried', rotation)
concurrent = [path for _, path, _ in requests('concurrent-login', 'A')]
check(concurrent.count('login') == 1, 'simultaneous requests share one new login', concurrent)
check(writes('toggle-off', 'A') == [('led/mode', {'mode': 'off'})], 'toggle off sends mode off', writes('toggle-off', 'A'))
check(writes('toggle-on', 'C') == [('led/mode', {'mode': 'movie'}), ('led/mode', {'mode': 'effect'})],
      'a light without movies falls back to built-in effects', writes('toggle-on', 'C'))
check(writes('selection', 'A') == [] and writes('selection', 'C') == [], 'unselected lights receive nothing')
check(writes('effect-movie', 'A') == [('movies/current', {'id': 1}), ('led/mode', {'mode': 'movie'})],
      'effect sends movies/current, then movie mode', writes('effect-movie', 'A'))
check(writes('effect-movie', 'B') == [] and ('GET', 'movies', None) in requests('effect-movie', 'B'),
      'a light missing the movie re-reads its movies and changes nothing')
check(writes('effect-builtin', 'B') == [('led/effects/current', {'effect_id': 3}), ('led/mode', {'mode': 'effect'})],
      'built-in effect sends effects/current, then effect mode', writes('effect-builtin', 'B'))
check(writes('effect-default', 'B') == [('movies/current', {'id': 0}), ('led/mode', {'mode': 'movie'})] and writes('effect-default', 'C') == [],
      'the default effect is the first movie; lights without it are left alone', (writes('effect-default', 'B'), writes('effect-default', 'C')))
check(writes('dim-to-off', 'A') == [('led/mode', {'mode': 'off'})], 'dimming off writes no brightness', writes('dim-to-off', 'A'))
check(writes('lower-while-off', 'A') == [], 'lowering an off light writes nothing', writes('lower-while-off', 'A'))
check(writes('on-after-dim', 'A') == [('led/mode', {'mode': 'movie'})], 'turning on restores the effect', writes('on-after-dim', 'A'))
check(writes('raise-from-off', 'A') == [('led/out/brightness', {'mode': 'enabled', 'type': 'A', 'value': 60}), ('led/mode', {'mode': 'movie'})],
      'raise from off: brightness turns it on, then the effect', writes('raise-from-off', 'A'))
fade = writes('fade', 'A')
values = [body['value'] for path, body in fade if path == 'led/out/brightness' and 'value' in body]
check(values == sorted(values, reverse=True) and len(values) >= 6 and min(values) >= 5
      and fade[-2:] == [('led/mode', {'mode': 'off'}), ('led/out/brightness', {'mode': 'disabled'})],
      'sleep steps brightness down, turns off, then removes dimming without turning the light on', fade)
check(writes('on-after-sleep', 'A') == [('led/mode', {'mode': 'movie'})], 'turning on after Sleep only sets the mode', writes('on-after-sleep', 'A'))
check(writes('effect-missing-after-sleep', 'B') == [], 'nothing is written to a light missing the effect', writes('effect-missing-after-sleep', 'B'))
interrupted = writes('fade-interrupted', 'A')
check(interrupted[-2:] == [('led/out/brightness', {'mode': 'enabled', 'type': 'A', 'value': 40}), ('led/mode', {'mode': 'movie'})],
      'an interrupted sleep restores brightness as the light turns on', interrupted)
off_during = writes('off-during-sleep', 'A')
check(off_during[-2:] == [('led/mode', {'mode': 'off'}), ('led/out/brightness', {'mode': 'disabled'})],
      'turning off during Sleep removes dimming after the light is off', off_during)
restarted = writes('fade-restarted', 'A')
check(restarted[-3:] == [('led/mode', {'mode': 'off'}), ('led/out/brightness', {'mode': 'disabled'}), ('led/mode', {'mode': 'movie'})],
      'a restarted Sleep turns off at full brightness, and the next turn on only sets the mode', restarted)
check(all(path == 'led/mode' for path, _ in writes('sleep-then-on', 'A')), 'a Sleep overtaken by Turn on writes no brightness', writes('sleep-then-on', 'A'))
check(writes('sleep-immediate', 'A') == [('led/mode', {'mode': 'off'}), ('led/out/brightness', {'mode': 'disabled'})],
      'immediate sleep turns off, then removes dimming', writes('sleep-immediate', 'A'))
check(writes('groups', 'B') == [] and ('GET', 'summary', None) in requests('groups', 'A'), 'a group action leaves other lights alone')
check(writes('next-effect', 'B') == [] and writes('next-effect', 'C') == [], 'next effect only changes the selected light')
live = [r for r in records if r['step'] == 'live-discovery']
check(not live, 'live discovery never touches the fixtures' if args.live else 'fixtures only')

for server in [*servers.values(), control]:
    server.shutdown()
if failures:
    sys.exit(f'{len(failures)} Twinkly check(s) failed')
print('All Twinkly checks passed')
