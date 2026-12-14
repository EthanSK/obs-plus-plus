@import Foundation;

/// The Live Gamer Ultra 2.1 video endpoint uses the USB port in its AVFoundation ID.
/// Only a previous exact selection can authorize following its serial to another port.
@interface OBSAVCaptureCard : NSObject
@property (readonly) NSString *deviceID;
@property (readonly) NSString *binding;
@property (readonly) BOOL superSpeed;

+ (BOOL)isCardID:(NSString *)deviceID;
+ (NSArray<OBSAVCaptureCard *> *)connectedCards;
+ (instancetype)cardWithUSBProperties:(NSDictionary *)properties;
+ (instancetype)uniqueCardForID:(NSString *)deviceID
                        binding:(NSString *)binding
                          cards:(NSArray<OBSAVCaptureCard *> *)cards;
@end
