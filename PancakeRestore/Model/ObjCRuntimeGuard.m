#import "ObjCRuntimeGuard.h"

@implementation ObjCRuntimeGuard

+ (nullable NSError *)catchException:(void (NS_NOESCAPE ^)(void))block {
    NSError *error = nil;
    @try {
        block();
    } @catch (NSException *exception) {
        NSString *detail = exception.reason ?: exception.name;
        error = [NSError errorWithDomain:@"ObjCRuntimeGuard"
                                    code:-1
                                userInfo:@{NSLocalizedDescriptionKey : detail ?: @"unknown exception"}];
    }
    return error;
}

@end
