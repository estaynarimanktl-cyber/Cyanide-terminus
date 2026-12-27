//
//  anitime.h
//  AniTime lockscreen clock (RemoteCall port): anime characters hold the
//  clock digits on the lockscreen, replacing the stock prominent time.
//  Static digit pack (AniTimeAssets/*.png shipped into SpringBoard);
//  digits are refreshed by a 1s tick loop in the Cyanide app process.
//

#ifndef anitime_h
#define anitime_h

#import <stdbool.h>

bool anitime_apply_in_session(void);
// Refresh digits if the minute changed; re-attach if SpringBoard rebuilt
// the lockscreen hierarchy. Returns false when SpringBoard is unreachable.
bool anitime_tick_in_session(void);
bool anitime_stop_in_session(void);
// Fast cleanup used when SpringBoard is about to die: no RemoteCall traffic.
bool anitime_stop_in_session_fast(void);
void anitime_forget_remote_state(void);
bool anitime_is_installed(void);

#endif /* anitime_h */
