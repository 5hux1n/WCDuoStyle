#pragma once
#import <UIKit/UIKit.h>

extern NSNotificationName const WCDTabBarSettingsDidChangeNotification;

BOOL WCDTabBarHideTitles(void);
BOOL WCDTabBarHideDiscover(void);
NSString *WCDTabBarTitle(NSUInteger index);
void WCDRegisterSettings(void);

@interface WCDSettingsViewController : UITableViewController
@end
