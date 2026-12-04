#import "WCDTabBarSettings.h"
#import <objc/message.h>
#import <objc/runtime.h>
#include <string.h>

NSNotificationName const WCDTabBarSettingsDidChangeNotification = @"WCDTabBarSettingsDidChange";
static NSString *const WCDHideTitlesKey = @"tab_bar_hide_titles";
static NSString *const WCDHideDiscoverKey = @"tab_bar_hide_discover";
static NSDictionary<NSString *, id> *WCDSettingsSnapshot;

static NSUserDefaults *WCDSettingsDefaults(void) {
    static NSUserDefaults *defaults;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        defaults = [[NSUserDefaults alloc] initWithSuiteName:@"im.mjh.wcduostyle"];
        WCDSettingsSnapshot = [defaults dictionaryRepresentation];
    });
    return defaults;
}

static NSString *WCDTitleKey(NSUInteger index) {
    NSArray<NSString *> *keys = @[@"tab_bar_title_main", @"tab_bar_title_contacts",
                                  @"tab_bar_title_discover", @"tab_bar_title_me"];
    return index < keys.count ? keys[index] : nil;
}

static id WCDSettingsValue(NSString *key) {
    NSUserDefaults *defaults = WCDSettingsDefaults();
    @synchronized (defaults) {
        return WCDSettingsSnapshot[key];
    }
}

BOOL WCDTabBarHideTitles(void) {
    return [WCDSettingsValue(WCDHideTitlesKey) boolValue];
}

BOOL WCDTabBarHideDiscover(void) {
    return [WCDSettingsValue(WCDHideDiscoverKey) boolValue];
}

NSString *WCDTabBarTitle(NSUInteger index) {
    NSString *key = WCDTitleKey(index);
    if (!key) return @"";
    id value = WCDSettingsValue(key);
    if (![value isKindOfClass:NSString.class]) return @"";
    return [value stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
}

static void WCDRefreshTabBars(UIView *view) {
    Class nativeBar = NSClassFromString(@"WCLiquidGlassTabBarView");
    if ([view isKindOfClass:UITabBar.class] ||
        (nativeBar && [view isKindOfClass:nativeBar])) {
        [view setNeedsLayout];
    }
    for (UIView *child in view.subviews) WCDRefreshTabBars(child);
}

static void WCDSaveSetting(NSString *key, id value) {
    NSUserDefaults *defaults = WCDSettingsDefaults();
    @synchronized (defaults) {
        [defaults setObject:value forKey:key];
        NSMutableDictionary *snapshot = [WCDSettingsSnapshot mutableCopy];
        snapshot[key] = value;
        WCDSettingsSnapshot = [snapshot copy];
    }
    [NSNotificationCenter.defaultCenter postNotificationName:WCDTabBarSettingsDidChangeNotification object:nil];
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            if (!window.hidden) WCDRefreshTabBars(window);
        }
    }
}

static BOOL WCDSettingsMethodMatches(Method method, const char *result, NSUInteger argumentCount) {
    if (!method) return NO;
    NSMethodSignature *signature = [NSMethodSignature signatureWithObjCTypes:method_getTypeEncoding(method)];
    if (signature.numberOfArguments != argumentCount + 2 ||
        strcmp(signature.methodReturnType, result) != 0) return NO;
    for (NSUInteger index = 0; index < argumentCount; index++) {
        if (strcmp([signature getArgumentTypeAtIndex:index + 2], @encode(id)) != 0) return NO;
    }
    return YES;
}

void WCDRegisterSettings(void) {
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ WCDRegisterSettings(); });
        return;
    }
    static __weak id registeredManager;
    static BOOL registering;
    if (registering) return;
    Class managerClass = NSClassFromString(@"WCPluginsMgr");
    SEL shared = NSSelectorFromString(@"sharedInstance");
    SEL registerController = NSSelectorFromString(@"registerControllerWithTitle:version:controller:");
    if (!WCDSettingsMethodMatches(class_getClassMethod(managerClass, shared), @encode(id), 0) ||
        !WCDSettingsMethodMatches(class_getInstanceMethod(managerClass, registerController), @encode(void), 3)) return;
    id manager = ((id (*)(id, SEL))objc_msgSend)(managerClass, shared);
    if (!manager || manager == registeredManager) return;
    registering = YES;
    ((void (*)(id, SEL, id, id, id))objc_msgSend)(manager, registerController,
        @"WCDuoStyle", @"1.4.0", NSStringFromClass(WCDSettingsViewController.class));
    registeredManager = manager;
    registering = NO;
}

@implementation WCDSettingsViewController

- (instancetype)init {
    return [self initWithStyle:UITableViewStyleInsetGrouped];
}

- (instancetype)initWithStyle:(UITableViewStyle)style {
    self = [super initWithStyle:UITableViewStyleInsetGrouped];
    if (self) self.hidesBottomBarWhenPushed = YES;
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"WCDuoStyle";
    self.tableView.estimatedRowHeight = 56;
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self.tableView reloadData];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 2;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return section == 0 ? 2 : 4;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    return section == 0 ? @"底栏显示" : @"标签名称";
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    return section == 0 ? @"隐藏发现后，底栏显示微信、通讯录和我。" :
        @"留空使用微信原有名称。隐藏标题时仍保留已设置的名称。";
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:nil];
    cell.textLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    cell.textLabel.adjustsFontForContentSizeCategory = YES;
    cell.textLabel.numberOfLines = 0;
    cell.detailTextLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    cell.detailTextLabel.adjustsFontForContentSizeCategory = YES;
    cell.detailTextLabel.textColor = UIColor.secondaryLabelColor;
    if (indexPath.section == 0) {
        UISwitch *toggle = [UISwitch new];
        toggle.tag = indexPath.row;
        BOOL hidesTitles = indexPath.row == 0;
        cell.textLabel.text = hidesTitles ? @"隐藏底栏标题" : @"隐藏发现页";
        toggle.on = hidesTitles ? WCDTabBarHideTitles() : WCDTabBarHideDiscover();
        toggle.accessibilityLabel = cell.textLabel.text;
        [toggle addTarget:self action:@selector(changeDisplaySetting:) forControlEvents:UIControlEventValueChanged];
        cell.accessoryView = toggle;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
    } else {
        cell.textLabel.text = @[@"微信", @"通讯录", @"发现", @"我"][indexPath.row];
        NSString *title = WCDTabBarTitle(indexPath.row);
        cell.detailTextLabel.text = title.length ? title : @"默认";
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    }
    return cell;
}

- (CGFloat)tableView:(UITableView *)tableView heightForRowAtIndexPath:(NSIndexPath *)indexPath {
    CGFloat lineHeight = [UIFont preferredFontForTextStyle:UIFontTextStyleBody].lineHeight;
    return MAX(52.0, lineHeight * 2.0 + 20.0);
}

- (void)changeDisplaySetting:(UISwitch *)sender {
    WCDSaveSetting(sender.tag == 0 ? WCDHideTitlesKey : WCDHideDiscoverKey, @(sender.isOn));
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section != 1) return;
    NSUInteger index = indexPath.row;
    NSString *name = @[@"微信", @"通讯录", @"发现", @"我"][index];
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:name
        message:@"设置底栏名称，留空恢复默认。" preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.text = WCDTabBarTitle(index);
        field.placeholder = @"默认名称";
        field.clearButtonMode = UITextFieldViewModeWhileEditing;
        field.accessibilityLabel = @"底栏名称";
    }];
    [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    __weak UIAlertController *weakAlert = alert;
    [alert addAction:[UIAlertAction actionWithTitle:@"保存" style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
        NSString *title = [weakAlert.textFields.firstObject.text
            stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] ?: @"";
        WCDSaveSetting(WCDTitleKey(index), title);
        [weakSelf.tableView reloadRowsAtIndexPaths:@[indexPath] withRowAnimation:UITableViewRowAnimationNone];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

@end
