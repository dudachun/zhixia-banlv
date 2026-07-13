#import "WhisperBridge.h"

#include <algorithm>
#include <thread>
#include "whisper.h"

NSErrorDomain const WhisperBridgeErrorDomain = @"WhisperBridgeErrorDomain";

@interface WhisperBridge ()
@property(nonatomic, assign) struct whisper_context * context;
@end

@implementation WhisperBridge

- (nullable instancetype)initWithModelPath:(NSString *)modelPath
                                    useGPU:(BOOL)useGPU
                                     error:(NSError * _Nullable * _Nullable)error {
    self = [super init];
    if (!self) {
        return nil;
    }

    if (modelPath.length == 0 || ![[NSFileManager defaultManager] fileExistsAtPath:modelPath]) {
        [self assignError:error code:1 description:@"没有找到 Whisper 模型文件。"];
        return nil;
    }

    struct whisper_context_params params = whisper_context_default_params();
    params.use_gpu = useGPU;
    params.flash_attn = false;

    self.context = whisper_init_from_file_with_params(modelPath.fileSystemRepresentation, params);
    if (self.context == nullptr) {
        [self assignError:error code:2 description:@"Whisper 模型加载失败。"];
        return nil;
    }

    return self;
}

- (void)dealloc {
    if (self.context != nullptr) {
        whisper_free(self.context);
        self.context = nullptr;
    }
}

- (nullable NSString *)transcribeFloatSamples:(NSData *)sampleData
                                      language:(NSString *)language
                                 initialPrompt:(NSString *)initialPrompt
                                         error:(NSError * _Nullable * _Nullable)error {
    if (self.context == nullptr) {
        [self assignError:error code:3 description:@"Whisper 尚未加载。"];
        return nil;
    }

    if (sampleData.length < sizeof(float) || sampleData.length % sizeof(float) != 0) {
        [self assignError:error code:4 description:@"音频数据为空或格式不正确。"];
        return nil;
    }

    const int sampleCount = static_cast<int>(sampleData.length / sizeof(float));
    const float * samples = static_cast<const float *>(sampleData.bytes);

    @synchronized (self) {
        struct whisper_full_params params = whisper_full_default_params(WHISPER_SAMPLING_GREEDY);
        const unsigned int hardwareThreads = std::thread::hardware_concurrency();
        params.n_threads = static_cast<int>(std::max(2u, std::min(4u, hardwareThreads == 0 ? 2u : hardwareThreads)));
        params.translate = false;
        params.no_context = true;
        params.single_segment = false;
        params.print_special = false;
        params.print_progress = false;
        params.print_realtime = false;
        params.print_timestamps = false;
        params.language = language.length > 0 ? language.UTF8String : "zh";
        params.initial_prompt = initialPrompt.length > 0 ? initialPrompt.UTF8String : nullptr;

        const int result = whisper_full(self.context, params, samples, sampleCount);
        if (result != 0) {
            [self assignError:error code:5 description:@"Whisper 识别失败。"];
            return nil;
        }

        const int segmentCount = whisper_full_n_segments(self.context);
        NSMutableString * transcript = [NSMutableString string];
        for (int index = 0; index < segmentCount; index++) {
            const char * segmentText = whisper_full_get_segment_text(self.context, index);
            if (segmentText == nullptr) {
                continue;
            }

            NSString * text = [NSString stringWithUTF8String:segmentText];
            if (text.length > 0) {
                [transcript appendString:text];
            }
        }

        NSString * trimmed = [transcript stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (trimmed.length == 0) {
            [self assignError:error code:6 description:@"这句话没有识别清楚。"];
            return nil;
        }

        return trimmed;
    }
}

- (void)assignError:(NSError * _Nullable * _Nullable)error
               code:(NSInteger)code
        description:(NSString *)description {
    if (error == nullptr) {
        return;
    }

    *error = [NSError errorWithDomain:WhisperBridgeErrorDomain
                                 code:code
                             userInfo:@{NSLocalizedDescriptionKey: description}];
}

@end
