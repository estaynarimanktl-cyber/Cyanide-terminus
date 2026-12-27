//
//  DuoLabViewController.m
//  Cyanide
//

#import "DuoLabViewController.h"
#import "LogTextView.h"
#import "kexploit/kexploit_opa334.h"
#import "kexploit/terminus_duo_selftest.h"
#import "terminus/sources/krw/duo_milestone.h"
#import "terminus/sources/krw/krw.h"

static NSString *const kDuoLabSelectedCaseKey = @"CyanideDuoLabSelectedCase";

static NSValue *DuoLabConfigValue(int32_t threadSelect, int32_t a15, int32_t kick) {
    KRWDuoExperimentConfig config = {threadSelect, a15, kick, 0};
    return [NSValue valueWithBytes:&config
                          objCType:@encode(KRWDuoExperimentConfig)];
}

@interface DuoLabViewController () <UITableViewDataSource, UITableViewDelegate>
@property (nonatomic, strong) UITableView *tableView;
@property (nonatomic, strong) UILabel *statusLabel;
@property (nonatomic, strong) UIButton *runButton;
@property (nonatomic, strong) UIButton *stopButton;
@property (nonatomic, strong) LogTextView *logView;
@property (nonatomic, strong) NSArray<NSDictionary *> *cases;
@property (nonatomic) NSInteger selectedIndex;
@property (nonatomic) BOOL busy;
@end

@implementation DuoLabViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Duo Lab";
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];

    self.cases = @[
        @{ @"title": @"Baseline: caller default (non-main)",
           @"config": DuoLabConfigValue(0, 0, 0) },
        @{ @"title": @"Main thread",
           @"config": DuoLabConfigValue(1, 0, 0) },
        @{ @"title": @"Main + A15 ROP/JOP keys",
           @"config": DuoLabConfigValue(1, 1, 0) },
        @{ @"title": @"Non-main + A15 keys",
           @"config": DuoLabConfigValue(2, 1, 0) },
        @{ @"title": @"Active scan + A15 keys",
           @"config": DuoLabConfigValue(3, 1, 0) },
        @{ @"title": @"Active scan + A15 keys + CPU AST kick",
           @"config": DuoLabConfigValue(3, 1, 1) },
        @{ @"title": @"Non-main + A15 keys + CPU AST kick",
           @"config": DuoLabConfigValue(2, 1, 1) },
        @{ @"title": @"Main + A15 keys + CPU AST kick",
           @"config": DuoLabConfigValue(1, 1, 1) },
    ];
    NSInteger saved = [[NSUserDefaults standardUserDefaults]
        integerForKey:kDuoLabSelectedCaseKey];
    self.selectedIndex = (saved >= 0 && saved < (NSInteger)self.cases.count) ? saved : 0;

    self.tableView = [[UITableView alloc] initWithFrame:CGRectZero
                                                  style:UITableViewStyleInsetGrouped];
    self.tableView.translatesAutoresizingMaskIntoConstraints = NO;
    self.tableView.dataSource = self;
    self.tableView.delegate = self;
    [self.tableView registerClass:[UITableViewCell class]
           forCellReuseIdentifier:@"case"];
    [self.view addSubview:self.tableView];

    self.statusLabel = [[UILabel alloc] init];
    self.statusLabel.translatesAutoresizingMaskIntoConstraints = NO;
    self.statusLabel.numberOfLines = 0;
    self.statusLabel.font = [UIFont monospacedSystemFontOfSize:11 weight:UIFontWeightRegular];
    self.statusLabel.textColor = [UIColor labelColor];
    [self.view addSubview:self.statusLabel];

    self.runButton = [UIButton buttonWithType:UIButtonTypeSystem];
    self.runButton.translatesAutoresizingMaskIntoConstraints = NO;
    [self.runButton setTitle:@"Run Duo Session (1/boot)" forState:UIControlStateNormal];
    self.runButton.titleLabel.font = [UIFont boldSystemFontOfSize:15];
    [self.runButton addTarget:self action:@selector(runTapped)
             forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:self.runButton];

    self.stopButton = [UIButton buttonWithType:UIButtonTypeSystem];
    self.stopButton.translatesAutoresizingMaskIntoConstraints = NO;
    [self.stopButton setTitle:@"Stop" forState:UIControlStateNormal];
    [self.stopButton addTarget:self action:@selector(stopTapped)
              forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:self.stopButton];

    self.logView = [[LogTextView alloc] initWithFrame:CGRectZero];
    self.logView.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:self.logView];

    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [self.tableView.topAnchor constraintEqualToAnchor:safe.topAnchor],
        [self.tableView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [self.tableView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [self.tableView.heightAnchor constraintEqualToConstant:250],

        [self.statusLabel.topAnchor constraintEqualToAnchor:self.tableView.bottomAnchor constant:6],
        [self.statusLabel.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:16],
        [self.statusLabel.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-16],

        [self.runButton.topAnchor constraintEqualToAnchor:self.statusLabel.bottomAnchor constant:8],
        [self.runButton.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:16],
        [self.runButton.heightAnchor constraintEqualToConstant:34],
        [self.runButton.trailingAnchor constraintEqualToAnchor:self.stopButton.leadingAnchor constant:-16],

        [self.stopButton.topAnchor constraintEqualToAnchor:self.runButton.topAnchor],
        [self.stopButton.centerYAnchor constraintEqualToAnchor:self.runButton.centerYAnchor],
        [self.stopButton.widthAnchor constraintEqualToConstant:70],
        [self.stopButton.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-16],

        [self.logView.topAnchor constraintEqualToAnchor:self.runButton.bottomAnchor constant:8],
        [self.logView.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor],
        [self.logView.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor],
        [self.logView.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor],
    ]];
    [self refreshStatus];
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [self refreshStatus];
}

- (void)refreshStatus {
    NSMutableString *text = [NSMutableString string];
    [text appendFormat:@"boot: %@\n", TerminusDuoAttemptBootUUID()];
    if (TerminusDuoBootAttemptConsumed()) {
        [text appendString:@"latch: CONSUMED — reboot before another attempt\n"];
    } else {
        [text appendString:@"latch: free — one attempt allowed this boot\n"];
    }
    if (TerminusDuoGeneralSessionActive()) {
        [text appendFormat:@"session: ACTIVE pid=%d\n",
            (int)krw_duo_general_session_pid()];
    } else if (TerminusDuoCleanupRequiresReboot()) {
        [text appendString:@"session: handler retained — reboot required\n"];
    } else {
        [text appendString:@"session: idle\n"];
    }
    [text appendFormat:@"last: %@", TerminusDuoLastResult()];
    self.statusLabel.text = text;
    self.runButton.enabled = !self.busy;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return (NSInteger)self.cases.count;
}

- (UITableViewCell *)tableView:(UITableView *)tableView
         cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"case"
                                                             forIndexPath:indexPath];
    cell.textLabel.text = self.cases[indexPath.row][@"title"];
    cell.textLabel.font = [UIFont systemFontOfSize:13];
    cell.textLabel.numberOfLines = 2;
    cell.accessoryType = indexPath.row == self.selectedIndex ?
        UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (self.busy) return;
    self.selectedIndex = indexPath.row;
    [[NSUserDefaults standardUserDefaults] setInteger:indexPath.row
                                               forKey:kDuoLabSelectedCaseKey];
    [tableView reloadData];
}

- (void)runTapped {
    if (self.busy) return;
    if (TerminusDuoBootAttemptConsumed() || TerminusDuoCleanupRequiresReboot()) {
        [self refreshStatus];
        UIAlertController *alert = [UIAlertController
            alertControllerWithTitle:@"Reboot required"
                             message:@"Only one Duo handler-installing attempt is allowed per boot. Reboot the iPhone, then run the next case."
                      preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"OK"
                                                  style:UIAlertActionStyleDefault
                                                handler:nil]];
        [self presentViewController:alert animated:YES completion:nil];
        return;
    }

    KRWDuoExperimentConfig config = {0};
    NSValue *value = self.cases[self.selectedIndex][@"config"];
    [value getValue:&config];
    NSString *title = self.cases[self.selectedIndex][@"title"];
    self.busy = YES;
    [self refreshStatus];
    self.statusLabel.text = [NSString stringWithFormat:@"running: %@", title];
    log_user("[DUO LAB] selected case=%ld config threadSelect=%d a15=%d kick=%d\n",
             (long)self.selectedIndex, config.threadSelect,
             config.machineKeysA15, config.propagateCpuPendingAST);

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        krw_duo_experiment_config_set(&config);
        if (!kexploit_krw_ready()) {
            log_user("[DUO LAB] KRW not ready, acquiring\n");
            (void)kexploit_opa334();
        }
        NSString *errorMessage = nil;
        BOOL ok = NO;
        if (!kexploit_krw_ready()) {
            errorMessage = @"KRW acquisition failed";
            TerminusDuoSetLastResult([NSString stringWithFormat:
                @"case %ld (%@) failed: %@", (long)self.selectedIndex,
                title, errorMessage]);
        } else {
            ok = TerminusDuoGeneralSessionStart(&errorMessage);
            if (!ok) {
                errorMessage = errorMessage ?: @"Duo general session failed";
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            self.busy = NO;
            [self refreshStatus];
            if (!ok) {
                log_user("[DUO LAB] case %ld failed: %s\n",
                         (long)self.selectedIndex,
                         errorMessage.UTF8String ?: "unknown");
            }
        });
    });
}

- (void)stopTapped {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        TerminusDuoGeneralSessionStop();
        dispatch_async(dispatch_get_main_queue(), ^{
            [self refreshStatus];
        });
    });
}

@end
