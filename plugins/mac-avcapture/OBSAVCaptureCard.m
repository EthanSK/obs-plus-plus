#import "OBSAVCaptureCard.h"
#import <CommonCrypto/CommonDigest.h>
#import <IOKit/IOKitLib.h>

@implementation OBSAVCaptureCard {
    NSString *_fingerprint;
}

+ (BOOL)isCardID:(NSString *)deviceID
{
    // The location is unpadded. Reject other ID schemes, including the audio and RGB endpoints.
    if (deviceID.length < 11 || deviceID.length > 18 || ![deviceID hasPrefix:@"0x"] ||
        ![deviceID hasSuffix:@"07ca2553"]) {
        return NO;
    }

    NSString *location = [deviceID substringWithRange:NSMakeRange(2, deviceID.length - 10)];
    NSCharacterSet *invalid = [NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdef"].invertedSet;
    return ![location hasPrefix:@"0"] && [location rangeOfCharacterFromSet:invalid].location == NSNotFound;
}

+ (instancetype)cardWithUSBProperties:(NSDictionary *)properties
{
    NSNumber *location = properties[@"locationID"];
    NSString *serial = properties[@"USB Serial Number"];
    if (![properties[@"idVendor"] isEqual:@0x07ca] || ![properties[@"idProduct"] isEqual:@0x2553] ||
        ![location isKindOfClass:NSNumber.class] || !location.unsignedIntValue ||
        ![serial isKindOfClass:NSString.class] || serial.length != 13 ||
        [serial rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"0123456789"].invertedSet]
                .location != NSNotFound ||
        [serial isEqualToString:[@"" stringByPaddingToLength:serial.length withString:[serial substringToIndex:1]
                                             startingAtIndex:0]] ||
        [serial isEqualToString:@"1234567890123"]) {
        return nil;
    }

    // Keep raw USB serials out of scene collections and diagnostics.
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(serial.UTF8String, (CC_LONG) serial.length, digest);
    OBSAVCaptureCard *card = [[self alloc] init];
    card->_deviceID = [NSString stringWithFormat:@"0x%x07ca2553", location.unsignedIntValue];
    card->_fingerprint = [[NSData dataWithBytes:digest length:sizeof(digest)] base64EncodedStringWithOptions:0];
    card->_binding = [NSString stringWithFormat:@"%@:%@", card.deviceID, card->_fingerprint];
    card->_superSpeed = [properties[@"UsbLinkSpeed"] unsignedLongLongValue] >= 5000000000ULL;
    return card;
}

+ (NSArray<OBSAVCaptureCard *> *)connectedCards
{
    io_iterator_t iterator = IO_OBJECT_NULL;
    NSMutableDictionary *matching = CFBridgingRelease(IOServiceMatching("IOUSBHostDevice"));
    if (!matching) {
        return nil;
    }
    matching[@"IOPropertyMatch"] = @{@"idVendor": @0x07ca, @"idProduct": @0x2553};
    if (IOServiceGetMatchingServices(kIOMainPortDefault, (__bridge_retained CFDictionaryRef) matching, &iterator) !=
        KERN_SUCCESS) {
        return nil;
    }

    NSMutableArray *cards = [NSMutableArray array];
    io_service_t service;
    while ((service = IOIteratorNext(iterator))) {
        CFMutableDictionaryRef properties = NULL;
        kern_return_t result = IORegistryEntryCreateCFProperties(service, &properties, kCFAllocatorDefault, 0);
        IOObjectRelease(service);
        if (result != KERN_SUCCESS) {
            cards = nil;  // A partial inventory cannot establish uniqueness.
            break;
        }
        OBSAVCaptureCard *card = [self cardWithUSBProperties:CFBridgingRelease(properties)];
        if (card) {
            [cards addObject:card];
        }
    }
    BOOL valid = IOIteratorIsValid(iterator);
    IOObjectRelease(iterator);
    return valid ? cards : nil;
}

+ (instancetype)uniqueCardForID:(NSString *)deviceID
                        binding:(NSString *)binding
                          cards:(NSArray<OBSAVCaptureCard *> *)cards
{
    if (![self isCardID:deviceID]) {
        return nil;
    }

    // Bind the fingerprint to the chosen ID so a manual change cannot inherit another card's identity.
    NSString *prefix = [deviceID stringByAppendingString:@":"];
    BOOL bound = [binding hasPrefix:prefix];
    OBSAVCaptureCard *match = nil;
    for (OBSAVCaptureCard *card in cards) {
        if (bound ? [binding isEqualToString:[prefix stringByAppendingString:card->_fingerprint]]
                  : [card.deviceID isEqualToString:deviceID]) {
            if (match) {
                return nil;
            }
            match = card;
        }
    }
    for (OBSAVCaptureCard *card in cards) {
        if (match && card != match &&
            ([card.deviceID isEqualToString:match.deviceID] ||
             [card->_fingerprint isEqualToString:match->_fingerprint])) {
            return nil;
        }
    }
    return match;
}

@end
