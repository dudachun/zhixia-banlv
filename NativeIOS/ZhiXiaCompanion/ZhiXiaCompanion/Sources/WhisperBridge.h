#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

extern NSErrorDomain const WhisperBridgeErrorDomain;

@interface WhisperBridge : NSObject

- (nullable instancetype)initWithModelPath:(NSString *)modelPath
                                    useGPU:(BOOL)useGPU
                                     error:(NSError * _Nullable * _Nullable)error NS_DESIGNATED_INITIALIZER;

- (instancetype)init NS_UNAVAILABLE;

- (nullable NSString *)transcribeFloatSamples:(NSData *)sampleData
                                      language:(NSString *)language
                                 initialPrompt:(NSString *)initialPrompt
                                         error:(NSError * _Nullable * _Nullable)error;

@end

NS_ASSUME_NONNULL_END
