#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>

// Настройки: непрозрачность от 0 до 1, максимальный размер шрифта.
static const CGFloat OverlayOpacity = 0.45;
static const CGFloat MaximumFontSize = 24.0;
static const NSTimeInterval ActivationDelay = 0.8;

// Вставьте свой ASCII-арт сюда. Перенос строки: \n, обратный слеш: \\.
// Для ровного рисунка сохраняйте пробелы в начале и конце строк.
static NSString *const ASCIIArt =
    @"        /\\_/\\        \n"
    @"       ( o.o )       \n"
    @"        > ^ <        \n"
    @"                     \n"
    @"   A S C I I  A R T  \n"
    @"      ZRAZEFINE      ";

@interface ZRASCIIOverlayView : UIView
@property(nonatomic, strong) UILabel *asciiLabel;
@end

@implementation ZRASCIIOverlayView
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = UIColor.clearColor;
        self.opaque = NO;
        self.userInteractionEnabled = NO;
        self.accessibilityElementsHidden = YES;
        self.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        self.layer.zPosition = 10000.0;
        self.asciiLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        self.asciiLabel.text = ASCIIArt;
        self.asciiLabel.textColor = UIColor.whiteColor;
        self.asciiLabel.backgroundColor = UIColor.clearColor;
        self.asciiLabel.alpha = OverlayOpacity;
        self.asciiLabel.numberOfLines = 0;
        self.asciiLabel.textAlignment = NSTextAlignmentCenter;
        self.asciiLabel.lineBreakMode = NSLineBreakByCharWrapping;
        self.asciiLabel.userInteractionEnabled = NO;
        [self addSubview:self.asciiLabel];
    }
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGRect area = CGRectInset(UIEdgeInsetsInsetRect(self.bounds, self.safeAreaInsets), 12, 12);
    if (area.size.width <= 0 || area.size.height <= 0) return;

    NSArray<NSString *> *lines = [ASCIIArt componentsSeparatedByString:@"\n"];
    CGFloat fontSize = MaximumFontSize;
    UIFont *font = nil;
    for (NSInteger step = 0; step < 100; step++) {
        font = [UIFont fontWithName:@"Menlo-Bold" size:fontSize];
        if (!font) font = [UIFont monospacedSystemFontOfSize:fontSize weight:UIFontWeightBold];
        CGFloat widest = 0;
        for (NSString *line in lines) {
            widest = MAX(widest, [line sizeWithAttributes:@{NSFontAttributeName:font}].width);
        }
        if ((widest <= area.size.width - 2 && font.lineHeight * lines.count <= area.size.height - 2) || fontSize <= 1.0) break;
        fontSize = MAX(1.0, fontSize - 0.25);
    }
    self.asciiLabel.font = font;
    self.asciiLabel.frame = area;
}
@end

static void RefreshASCIIOverlay(void) {
    UIApplication *app = UIApplication.sharedApplication;
    if (app.applicationState != UIApplicationStateActive) return;

    for (UIScene *scene in app.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class] || scene.activationState != UISceneActivationStateForegroundActive) continue;
        UIWindowScene *windowScene = (UIWindowScene *)scene;
        UIWindow *keyWindow = nil;
        for (UIWindow *window in windowScene.windows) {
            if (window.isKeyWindow && !window.hidden && window.alpha > 0) {
                keyWindow = window;
                break;
            }
        }
        // Не создаём отдельное окно и не меняем текущий key window.
        for (UIWindow *window in windowScene.windows) {
            ZRASCIIOverlayView *existing = nil;
            for (UIView *view in window.subviews) {
                if ([view isKindOfClass:ZRASCIIOverlayView.class]) {
                    existing = (ZRASCIIOverlayView *)view;
                    break;
                }
            }
            if (window != keyWindow) {
                [existing removeFromSuperview];
                continue;
            }
            if (!existing) {
                existing = [[ZRASCIIOverlayView alloc] initWithFrame:window.bounds];
                [window addSubview:existing];
            }
            existing.frame = window.bounds;
            [window bringSubviewToFront:existing];
            [existing setNeedsLayout];
        }
    }
}

// Объединяем близкие по времени уведомления в одно обновление.
// Все обращения к UIKit выполняются на главном потоке.
static NSUInteger RefreshGeneration = 0;
static void ScheduleOverlayRefresh(void) {
    NSUInteger generation = ++RefreshGeneration;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(ActivationDelay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (generation == RefreshGeneration) RefreshASCIIOverlay();
    });
}

// Logos-конструктор без хуков: Substrate / ElleKit не требуются.
%config(generator=internal);
%ctor {
    @autoreleasepool {
        dispatch_async(dispatch_get_main_queue(), ^{
            NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
            NSArray<NSNotificationName> *names = @[
                UIApplicationDidBecomeActiveNotification,
                UISceneDidActivateNotification,
                UIWindowDidBecomeKeyNotification
            ];
            for (NSNotificationName name in names) {
                [center addObserverForName:name object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
                    (void)note;
                    ScheduleOverlayRefresh();
                }];
            }
            ScheduleOverlayRefresh();
        });
    }
}
