//
//  TTModeTwinklyDiscovery.m
//  Turn Touch Mac
//
//  Created by Samuel Clay on 11/28/26.
//  Copyright © 2026 Turn Touch. All rights reserved.
//

#import "TTModeTwinklyDiscovery.h"
#include <arpa/inet.h>
#include <ifaddrs.h>
#include <net/if.h>
#include <sys/socket.h>
#include <unistd.h>

static uint16_t const kTwinklyDiscoveryPort = 5555;
static NSTimeInterval const kTwinklyBroadcastListenTime = 3.0;
static NSTimeInterval const kTwinklyGestaltTimeout = 3.0;
static NSTimeInterval const kTwinklyScanTimeout = 1.5;
static NSInteger const kTwinklyScanConcurrency = 40;

@implementation TTModeTwinklyDiscovery

#pragma mark - Interfaces

+ (void)enumerateIPv4Interfaces:(void (^)(struct ifaddrs *interface, struct sockaddr_in *address))block {
    struct ifaddrs *interfaces = NULL;
    if (getifaddrs(&interfaces) != 0) return;
    for (struct ifaddrs *interface = interfaces; interface; interface = interface->ifa_next) {
        if (!interface->ifa_addr || interface->ifa_addr->sa_family != AF_INET) continue;
        // Skip loopback, VPN tunnels (point-to-point), and interfaces that are down.
        if (interface->ifa_flags & (IFF_LOOPBACK | IFF_POINTOPOINT)) continue;
        if (!(interface->ifa_flags & IFF_UP)) continue;
        if (interface->ifa_netmask && interface->ifa_netmask->sa_family == AF_INET) {
            uint32_t mask = ntohl(((struct sockaddr_in *)interface->ifa_netmask)->sin_addr.s_addr);
            if (mask == 0xFFFFFFFF) continue;
        }
        block(interface, (struct sockaddr_in *)interface->ifa_addr);
    }
    freeifaddrs(interfaces);
}

+ (NSArray<NSString *> *)localSubnetPrefixes {
    NSMutableOrderedSet<NSString *> *prefixes = [NSMutableOrderedSet orderedSet];
    [self enumerateIPv4Interfaces:^(struct ifaddrs *interface, struct sockaddr_in *address) {
        char buffer[INET_ADDRSTRLEN];
        inet_ntop(AF_INET, &address->sin_addr, buffer, sizeof(buffer));
        NSArray *octets = [[NSString stringWithUTF8String:buffer] componentsSeparatedByString:@"."];
        if (octets.count == 4) {
            [prefixes addObject:[NSString stringWithFormat:@"%@.%@.%@", octets[0], octets[1], octets[2]]];
        }
    }];
    return prefixes.array;
}

+ (NSArray<NSString *> *)broadcastAddresses {
    NSMutableOrderedSet<NSString *> *addresses = [NSMutableOrderedSet orderedSetWithObject:@"255.255.255.255"];
    [self enumerateIPv4Interfaces:^(struct ifaddrs *interface, struct sockaddr_in *address) {
        if (!(interface->ifa_flags & IFF_BROADCAST) || !interface->ifa_dstaddr) return;
        char buffer[INET_ADDRSTRLEN];
        inet_ntop(AF_INET, &((struct sockaddr_in *)interface->ifa_dstaddr)->sin_addr, buffer, sizeof(buffer));
        [addresses addObject:[NSString stringWithUTF8String:buffer]];
    }];
    return addresses.array;
}

#pragma mark - UDP broadcast

// Blocking; call off the main thread. Returns the addresses that answered.
+ (NSArray<NSString *> *)broadcastForAddresses {
    int sock = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP);
    if (sock < 0) return @[];

    int yes = 1;
    setsockopt(sock, SOL_SOCKET, SO_BROADCAST, &yes, sizeof(yes));
    struct timeval timeout = {0, 250000};
    setsockopt(sock, SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof(timeout));

    struct sockaddr_in local = {0};
    local.sin_family = AF_INET;
    local.sin_addr.s_addr = htonl(INADDR_ANY);
    local.sin_port = 0;
    if (bind(sock, (struct sockaddr *)&local, sizeof(local)) < 0) {
        close(sock);
        return @[];
    }

    const char message[] = "\x01" "discover";
    NSArray<NSString *> *targets = [self broadcastAddresses];
    NSMutableOrderedSet<NSString *> *found = [NSMutableOrderedSet orderedSet];
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:kTwinklyBroadcastListenTime];
    NSDate *nextSend = [NSDate distantPast];

    while ([deadline timeIntervalSinceNow] > 0) {
        // UDP is lossy, so repeat the broadcast once a second while listening.
        if ([nextSend timeIntervalSinceNow] <= 0) {
            for (NSString *target in targets) {
                struct sockaddr_in destination = {0};
                destination.sin_family = AF_INET;
                destination.sin_port = htons(kTwinklyDiscoveryPort);
                inet_pton(AF_INET, target.UTF8String, &destination.sin_addr);
                sendto(sock, message, sizeof(message) - 1, 0, (struct sockaddr *)&destination, sizeof(destination));
            }
            nextSend = [NSDate dateWithTimeIntervalSinceNow:1.0];
        }

        uint8_t buffer[512];
        struct sockaddr_in sender = {0};
        socklen_t senderLength = sizeof(sender);
        ssize_t length = recvfrom(sock, buffer, sizeof(buffer), 0, (struct sockaddr *)&sender, &senderLength);
        // A reply is the light's IP (4 bytes), "OK", then its Twinkly_XXXXXX id.
        if (length >= 6 && buffer[4] == 'O' && buffer[5] == 'K') {
            char address[INET_ADDRSTRLEN];
            inet_ntop(AF_INET, &sender.sin_addr, address, sizeof(address));
            [found addObject:[NSString stringWithUTF8String:address]];
        }
    }
    close(sock);
    return found.array;
}

#pragma mark - Discovery

+ (void)describeAddresses:(NSArray<NSString *> *)addresses
                  timeout:(NSTimeInterval)timeout
              concurrency:(NSInteger)concurrency
               completion:(void (^)(NSArray<TTModeTwinklyDevice *> *devices))completion {
    if (!addresses.count) {
        completion(@[]);
        return;
    }
    NSMutableArray<NSString *> *queue = [addresses mutableCopy];
    NSMutableDictionary<NSString *, TTModeTwinklyDevice *> *devices = [NSMutableDictionary dictionary];
    __block NSInteger outstanding = 0;
    // Keeps up to `concurrency` requests in flight. Runs on the main queue, where
    // the gestalt completions arrive. Cleared when done to break the block's self-reference.
    __block void (^pump)(void) = nil;
    pump = ^{
        while (outstanding < concurrency && queue.count) {
            NSString *address = queue.firstObject;
            [queue removeObjectAtIndex:0];
            outstanding++;
            [TTModeTwinklyDevice fetchGestaltAtAddress:address timeout:timeout completion:^(NSDictionary *gestalt, NSError *error) {
                outstanding--;
                TTModeTwinklyDevice *device = [TTModeTwinklyDevice deviceWithGestalt:gestalt ipAddress:address];
                if (device && !devices[device.identifier]) {
                    devices[device.identifier] = device;
                }
                if (!queue.count && outstanding == 0) {
                    pump = nil;
                    completion(devices.allValues);
                    return;
                }
                pump();
            }];
        }
    };
    pump();
}

+ (void)discoverWithKnownAddresses:(NSArray<NSString *> *)knownAddresses
                        completion:(void (^)(NSArray<TTModeTwinklyDevice *> *devices))completion {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSArray<NSString *> *answered = [self broadcastForAddresses];
        NSLog(@" ---> Twinkly broadcast answered by: %@", answered);

        dispatch_async(dispatch_get_main_queue(), ^{
            NSMutableOrderedSet<NSString *> *addresses = [NSMutableOrderedSet orderedSetWithArray:answered];
            [addresses addObjectsFromArray:knownAddresses];

            [self describeAddresses:addresses.array timeout:kTwinklyGestaltTimeout concurrency:8 completion:^(NSArray<TTModeTwinklyDevice *> *devices) {
                if (answered.count) {
                    completion(devices);
                    return;
                }

                // Nothing answered the broadcast: ask every address on the local networks.
                NSMutableArray<NSString *> *scan = [NSMutableArray array];
                for (NSString *prefix in [self localSubnetPrefixes]) {
                    for (NSInteger host = 1; host <= 254; host++) {
                        NSString *address = [NSString stringWithFormat:@"%@.%ld", prefix, (long)host];
                        if (![addresses containsObject:address]) [scan addObject:address];
                    }
                }
                NSLog(@" ---> Twinkly scanning %lu addresses", (unsigned long)scan.count);
                [self describeAddresses:scan timeout:kTwinklyScanTimeout concurrency:kTwinklyScanConcurrency
                             completion:^(NSArray<TTModeTwinklyDevice *> *scanned) {
                    NSMutableDictionary<NSString *, TTModeTwinklyDevice *> *merged = [NSMutableDictionary dictionary];
                    for (TTModeTwinklyDevice *device in [devices arrayByAddingObjectsFromArray:scanned]) {
                        if (!merged[device.identifier]) merged[device.identifier] = device;
                    }
                    completion(merged.allValues);
                }];
            }];
        });
    });
}

@end
