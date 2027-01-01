#import "AMLog.h"

BOOL gAMLogging = YES;

static NSString *LogPath(void) {
    NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    return [docs stringByAppendingPathComponent:@"AMCoverArt-log.txt"];
}

void AMLogReset(void) {
    if (!gAMLogging) return;
    [NSFileManager.defaultManager createDirectoryAtPath:LogPath().stringByDeletingLastPathComponent
                            withIntermediateDirectories:YES attributes:nil error:NULL];
    // Kept across launches so a capture is not lost; started over once it grows large.
    NSDictionary *attributes = [NSFileManager.defaultManager attributesOfItemAtPath:LogPath() error:NULL];
    if (!attributes || [attributes fileSize] > 600 * 1024)
        [NSData.data writeToFile:LogPath() atomically:NO];
}

void AMLog(NSString *format, ...) {
    if (!gAMLogging) return;
    va_list args;
    va_start(args, format);
    NSString *message = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    NSLog(@"[AMCoverArt] %@", message);
    @synchronized (NSFileManager.class) {
        NSFileHandle *file = [NSFileHandle fileHandleForWritingAtPath:LogPath()];
        [file seekToEndOfFile];
        [file writeData:[[NSString stringWithFormat:@"%@ %@\n", NSDate.date, message] dataUsingEncoding:NSUTF8StringEncoding]];
        [file closeFile];
    }
}
