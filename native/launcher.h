#pragma once
#import <AppKit/AppKit.h>
#include <stdint.h>

NSString *bl_resource(NSString *name);
void bl_emit(NSArray<NSString *> *fields);
uint64_t bl_return(NSString *text);
NSString *bl_string(const uint8_t *bytes, uint64_t len);
CGImageRef bl_picture(NSString *spec) CF_RETURNS_RETAINED;
