#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>

// Настройки: полностью непрозрачный чёрный фон, максимальный размер шрифта.
// Цвета рисунка задаются в функции ASCIIColor ниже.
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

// Радужный градиент по символам и строкам. Цвета насыщенные на чёрном фоне.
// Для своей палитры измените значения оттенка, насыщенности и яркости.
static UIColor *ASCIIColor(NSUInteger row, NSUInteger column) {
    CGFloat hue = (CGFloat)((row * 23 + column * 5 + 165) % 360) / 360.0;
    return [UIColor colorWithHue:hue saturation:0.78 brightness:1.0 alpha:1.0];
}

static NSAttributedString *ColoredASCIIArt(UIFont *font) {
    NSMutableParagraphStyle *paragraph = [[NSMutableParagraphStyle alloc] init];
    paragraph.alignment = NSTextAlignmentCenter;
    paragraph.lineBreakMode = NSLineBreakByCharWrapping;
    NSMutableAttributedString *result = [[NSMutableAttributedString alloc]
        initWithString:ASCIIArt attributes:@{
            NSFontAttributeName: font,
            NSParagraphStyleAttributeName: paragraph,
            NSForegroundColorAttributeName: UIColor.whiteColor
        }];
    NSUInteger row = 0;
    NSUInteger column = 0;
    for (NSUInteger i = 0; i < ASCIIArt.length; i++) {
        unichar character = [ASCIIArt characterAtIndex:i];
        if (character == '\n') {
            row++;
            column = 0;
            continue;
        }
        if (character != ' ') {
            [result addAttribute:NSForegroundColorAttributeName
                           value:ASCIIColor(row, column)
                           range:NSMakeRange(i, 1)];
        }
        column++;
    }
    return result;
}

@interface ZRASCIIOverlayView : UIView
@property(nonatomic, strong) UILabel *asciiLabel;
@end

@implementation ZRASCIIOverlayView
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = UIColor.blackColor;
        self.opaque = YES;
        self.alpha = 1.0;
        self.userInteractionEnabled = NO;
        self.accessibilityElementsHidden = YES;
        self.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        self.layer.zPosition = 10000.0;
        self.asciiLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        self.asciiLabel.backgroundColor = UIColor.clearColor;
        self.asciiLabel.alpha = 1.0;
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
    self.asciiLabel.attributedText = ColoredASCIIArt(font);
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
