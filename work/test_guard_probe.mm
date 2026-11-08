#import <Foundation/Foundation.h>
#import <objc/message.h>
#import <objc/runtime.h>
#include <arpa/inet.h>
#include <sys/socket.h>
#include <unistd.h>
#include <errno.h>
#include <fcntl.h>

__attribute__((constructor)) static void ProbeIsolation(void) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,3*NSEC_PER_SEC),dispatch_get_main_queue(),^{
        Class guard=objc_getClass("HaoGouTestIsolation");
        NSMutableDictionary *report=[((id(*)(id,SEL))objc_msgSend)((id)guard,sel_registerName("status")) mutableCopy];
        struct sockaddr_in destination={};
        destination.sin_len=sizeof(destination);destination.sin_family=AF_INET;
        destination.sin_port=htons(9);inet_pton(AF_INET,"127.0.0.1",&destination.sin_addr);
        int tcp=socket(AF_INET,SOCK_STREAM,0);
        int result=tcp<0?-1:connect(tcp,(struct sockaddr *)&destination,sizeof(destination));
        BOOL tcpDenied=result<0 && (errno==EPERM || errno==EACCES);
        if (tcp>=0) close(tcp);
        int udp=socket(AF_INET,SOCK_DGRAM,0);
        result=udp<0?-1:(int)sendto(udp,"",0,0,(struct sockaddr *)&destination,sizeof(destination));
        BOOL udpDenied=result<0 && (errno==EPERM || errno==EACCES);
        if (udp>=0) close(udp);
        report[@"tcp_denied"]=@(tcpDenied);report[@"udp_denied"]=@(udpDenied);
        NSString *agent=[NSHomeDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"Library/LaunchAgents/.HaoGou-write-probe-%d",getpid()]];
        int descriptor=open(agent.fileSystemRepresentation,O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW,0600);
        BOOL agentsDenied=descriptor<0 && (errno==EPERM || errno==EACCES);
        if (descriptor>=0) { close(descriptor); unlink(agent.fileSystemRepresentation); }
        report[@"launch_agents_write_denied"]=@(agentsDenied);
        report[@"passed"]=@([report[@"sandbox_ready"] boolValue] && [report[@"production_reads_denied"] boolValue] && [report[@"production_writes_denied"] boolValue] &&
            [report[@"native_temp_redirect_ready"] boolValue] && [report[@"shared_native_temp_read_denied"] boolValue] && tcpDenied && udpDenied && agentsDenied);
        NSData *data=[NSJSONSerialization dataWithJSONObject:report options:NSJSONWritingPrettyPrinted error:nil];
        [data writeToFile:[NSString stringWithUTF8String:getenv("HAOGOU_GUARD_REPORT")] atomically:YES];
    });
}
