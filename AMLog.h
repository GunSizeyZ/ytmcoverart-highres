#import <Foundation/Foundation.h>
// Appends a line to Documents/AMCoverArt-log.txt, if logging is on.
extern BOOL gAMLogging;
void AMLog(NSString *format, ...) NS_FORMAT_FUNCTION(1, 2);
void AMLogReset(void);
