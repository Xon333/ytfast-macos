#ifndef YTFAST_BRIDGE_H
#define YTFAST_BRIDGE_H
// Claim before entering AppKit. Start, call and stop use the serial bridge queue.
// Release each returned string once with ytfast_free. wake is nonblocking.
char *ytfast_claim(void (*wake)(void));
char *ytfast_start(void);
char *ytfast_call(const char *request);
void ytfast_free(char *response);
void ytfast_stop(void);
#endif
