#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <CoreGraphics/CoreGraphics.h>
#import <math.h>
#import <AVFoundation/AVFoundation.h>
#import <CoreImage/CoreImage.h>
#import <CoreVideo/CoreVideo.h>
#import <ReplayKit/ReplayKit.h>
#import <stdint.h>
#import <string.h>

// Настройки живого фильтра, сохраняемые отдельно для каждого приложения.
typedef struct {
    BOOL enabled, colored, inverted, video;
    NSInteger detail, fps;
    CGFloat brightness, contrast;
} ZRSettings;
static ZRSettings Defaults(void) { return (ZRSettings){YES,YES,NO,YES,1,20,1.0,1.0}; }
static NSString *const PrefKey = @"com.zrazefine.ascii.settings.v3";
static ZRSettings LoadSettings(void) {
    ZRSettings c=Defaults();
    NSDictionary *d=[NSUserDefaults.standardUserDefaults dictionaryForKey:PrefKey];
    if (!d) return c;
    c.enabled=[d[@"enabled"] boolValue]; c.colored=[d[@"colored"] boolValue];
    c.inverted=[d[@"inverted"] boolValue]; c.video=[d[@"video"] boolValue];
    c.detail=MAX(0,MIN(3,[d[@"detail"] integerValue]));
    NSInteger f=[d[@"fps"] integerValue]; c.fps=(f==10||f==20||f==30||f==60)?f:20;
    c.brightness=MAX(0.5,MIN(1.5,[d[@"brightness"] doubleValue]));
    c.contrast=MAX(0.5,MIN(2.0,[d[@"contrast"] doubleValue]));
    return c;
}
static void SaveSettings(ZRSettings c) {
    [NSUserDefaults.standardUserDefaults setObject:@{@"enabled":@(c.enabled),@"colored":@(c.colored),@"inverted":@(c.inverted),@"video":@(c.video),@"detail":@(c.detail),@"fps":@(c.fps),@"brightness":@(c.brightness),@"contrast":@(c.contrast)} forKey:PrefKey];
}
static unsigned Adjust(unsigned v, ZRSettings c) {
    double n=((double)v-127.5)*c.contrast+127.5;
    n*=c.brightness;
    unsigned result=(unsigned)lrint(MAX(0.0,MIN(255.0,n)));
    return c.inverted?255-result:result;
}
static const NSUInteger GlyphWidth = 12;
static const NSUInteger GlyphHeight = 20;
static const char Ramp[] = " .:-=+*#%@";
static uint8_t Glyphs[sizeof(Ramp)-1][12*20];
static BOOL GlyphsReady = NO;

// Конвертация CGImage в RGBA; однозначный порядок байтов.
static BOOL ReadRGBA(CGImageRef image, uint8_t *pixels, size_t width, size_t height) {
    if (!image || !pixels || !width || !height) return NO;
    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(pixels, width, height, 8, width*4, space,
        kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(space);
    if (!ctx) return NO;
    CGContextSetBlendMode(ctx, kCGBlendModeCopy);
    CGContextSetInterpolationQuality(ctx, kCGInterpolationMedium);
    CGContextDrawImage(ctx, CGRectMake(0,0,width,height), image);
    CGContextRelease(ctx);
    return YES;
}

static UIGraphicsImageRendererFormat *RasterFormat(void) {
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat defaultFormat];
    format.scale = 1.0;
    format.opaque = YES;
    format.preferredRange = UIGraphicsImageRendererFormatRangeStandard;
    return format;
}

// Один раз создаём атлас моноширинных символов вместо тысяч UILabel на кадр.
static BOOL PrepareGlyphs(void) {
    if (GlyphsReady) return YES;
    UIFont *font = [UIFont fontWithName:@"Menlo-Bold" size:16];
    if (!font) font = [UIFont monospacedSystemFontOfSize:16 weight:UIFontWeightBold];
    NSDictionary *attrs = @{NSFontAttributeName:font, NSForegroundColorAttributeName:UIColor.whiteColor};
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc]
        initWithSize:CGSizeMake(GlyphWidth,GlyphHeight) format:RasterFormat()];
    for (NSUInteger i=0; i<sizeof(Ramp)-1; i++) {
        NSString *s = [NSString stringWithFormat:@"%c", Ramp[i]];
        CGSize size = [s sizeWithAttributes:attrs];
        UIImage *im = [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
            [UIColor.blackColor setFill];
            UIRectFill(CGRectMake(0,0,GlyphWidth,GlyphHeight));
            [s drawAtPoint:CGPointMake((GlyphWidth-size.width)/2.0, (GlyphHeight-size.height)/2.0) withAttributes:attrs];
        }];
        uint8_t pixels[12*20*4] = {0};
        if (!ReadRGBA(im.CGImage, pixels, GlyphWidth, GlyphHeight)) return NO;
        for (NSUInteger p=0; p<GlyphWidth*GlyphHeight; p++) Glyphs[i][p] = pixels[p*4];
    }
    GlyphsReady = YES;
    return YES;
}

// Кадр берётся только из собственного окна приложения, не из экрана системы.
// Снимки не записываются на диск и не отправляются по сети.
static NSData *CaptureWindow(UIWindow *window, NSUInteger cols, NSUInteger rows) {
    __block BOOL ok = NO;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc]
        initWithSize:CGSizeMake(cols,rows) format:RasterFormat()];
    UIImage *im = [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
        [UIColor.blackColor setFill];
        UIRectFill(CGRectMake(0,0,cols,rows));
        CGContextRef cg = context.CGContext;
        CGContextSaveGState(cg);
        CGContextScaleCTM(cg, (CGFloat)cols/window.bounds.size.width, (CGFloat)rows/window.bounds.size.height);
        ok = [window drawViewHierarchyInRect:CGRectMake(0,0,window.bounds.size.width,window.bounds.size.height) afterScreenUpdates:NO];
        CGContextRestoreGState(cg);
    }];
    if (!ok || !im.CGImage) return nil;
    NSMutableData *data = [NSMutableData dataWithLength:cols*rows*4];
    if (!ReadRGBA(im.CGImage, data.mutableBytes, cols, rows)) return nil;
    return data;
}

// Создаём цветной растр ASCII. Цвет каждого символа берётся из исходного кадра.
// Фон полностью чёрный; символ подбирается по яркости пикселя.
static UIImage *RenderASCII(NSData *sample, NSUInteger cols, NSUInteger rows, ZRSettings config) {
    if (sample.length != cols*rows*4 || !GlyphsReady) return nil;
    const uint8_t *src = sample.bytes;
    const NSUInteger width = cols*GlyphWidth, height = rows*GlyphHeight;
    NSMutableData *output = [NSMutableData dataWithLength:width*height*4];
    uint8_t *dst = output.mutableBytes;
    for (NSUInteger y=0;y<rows;y++) {
        for (NSUInteger x=0;x<cols;x++) {
            const uint8_t *p = src + (y*cols+x)*4;
            unsigned r=Adjust(p[0],config), g=Adjust(p[1],config), b=Adjust(p[2],config);
            const unsigned peak = MAX(r,MAX(g,b));
            const unsigned luma = (54*r+183*g+19*b) >> 8;
            if (!config.colored) r=g=b=luma;
            // Смешение яркости с максимумом каналов помогает сохранить насыщенные цвета.
            const unsigned tone = config.colored?(3*luma+2*peak)/5:luma;
            NSUInteger index = (tone*(sizeof(Ramp)-2)+127)/255;
            const uint8_t *mask = Glyphs[index];
            for (NSUInteger gy=0;gy<GlyphHeight;gy++) {
                uint8_t *d = dst+((y*GlyphHeight+gy)*width+x*GlyphWidth)*4;
                for (NSUInteger gx=0;gx<GlyphWidth;gx++,d+=4) {
                    unsigned a = mask[gy*GlyphWidth+gx];
                    d[0]=(uint8_t)((r*a+127)/255);
                    d[1]=(uint8_t)((g*a+127)/255);
                    d[2]=(uint8_t)((b*a+127)/255);
                    d[3]=255;
                }
            }
        }
    }
    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    CGDataProviderRef provider = CGDataProviderCreateWithCFData((__bridge CFDataRef)output);
    if (!provider) { CGColorSpaceRelease(space); return nil; }
    CGImageRef image = CGImageCreate(width,height,8,32,width*4,space,
        kCGImageAlphaNoneSkipLast | kCGBitmapByteOrder32Big,provider,NULL,false,kCGRenderingIntentDefault);
    UIImage *result = image ? [UIImage imageWithCGImage:image scale:1 orientation:UIImageOrientationUp] : nil;
    if (image) CGImageRelease(image);
    CGDataProviderRelease(provider);
    CGColorSpaceRelease(space);
    return result;
}

// Only public, unprotected AVPlayerItem video outputs. No screen-wide capture.
@interface ZRVideoEntry : NSObject
@property(nonatomic,strong) AVPlayerItem *item;
@property(nonatomic,strong) AVPlayerItemVideoOutput *output;
@property(nonatomic,strong) UIImage *frame;
@property(nonatomic) BOOL active;
@property(nonatomic,copy) NSString *status;
@end
@implementation ZRVideoEntry
@end

@interface ZRVideoSampler : NSObject
@property(nonatomic,strong) NSMutableDictionary<NSValue *, ZRVideoEntry *> *entries;
@property(nonatomic,strong) CIContext *context;
@property(nonatomic,copy) NSString *diagnostic;
- (NSData *)augment:(NSData *)sample window:(UIWindow *)window cols:(NSUInteger)cols rows:(NSUInteger)rows;
- (void)reset;
@end
@implementation ZRVideoSampler
- (instancetype)init {
    if ((self=[super init])) { _entries=[NSMutableDictionary new]; _context=[CIContext contextWithOptions:@{kCIContextCacheIntermediates:@NO}]; }
    return self;
}
- (void)discard:(ZRVideoEntry *)entry {
    entry.active=NO;
    if (entry.output) [entry.item removeOutput:entry.output];
    entry.output=nil; entry.frame=nil;
}
- (void)reset {
    for (ZRVideoEntry *entry in self.entries.allValues) [self discard:entry];
    [self.entries removeAllObjects];
}
- (ZRVideoEntry *)entryForItem:(AVPlayerItem *)item {
    NSValue *key=[NSValue valueWithNonretainedObject:item];
    ZRVideoEntry *entry=self.entries[key];
    if (entry) return entry;
    entry=[ZRVideoEntry new]; entry.item=item; entry.active=YES; entry.status=@"проверка источника"; self.entries[key]=entry;
    AVAsset *asset=item.asset;
    __weak ZRVideoEntry *weakEntry=entry;
    // Fail closed for protected content or if the protection status cannot be established.
    [asset loadValuesAsynchronouslyForKeys:@[@"hasProtectedContent"] completionHandler:^{
        dispatch_async(dispatch_get_main_queue(), ^{
            ZRVideoEntry *e=weakEntry;
            if (!e.active) return;
            if ([asset statusOfValueForKey:@"hasProtectedContent" error:NULL]!=AVKeyValueStatusLoaded) { e.status=@"статус защиты неизвестен"; return; }
            if (asset.hasProtectedContent) { e.status=@"защищённое видео"; return; }
            e.output=[[AVPlayerItemVideoOutput alloc] initWithPixelBufferAttributes:@{(__bridge NSString *)kCVPixelBufferPixelFormatTypeKey:@(kCVPixelFormatType_32BGRA)}];
            e.output.suppressesPlayerRendering=NO;
            [e.item addOutput:e.output];
            e.status=@"ожидание кадра";
        });
    }];
    return entry;
}
- (UIImage *)frameForEntry:(ZRVideoEntry *)entry cols:(NSUInteger)cols rows:(NSUInteger)rows {
    if (!entry.output) return nil;
    CMTime t=[entry.output itemTimeForHostTime:CACurrentMediaTime()];
    if (!CMTIME_IS_NUMERIC(t)) t=entry.item.currentTime;
    if (CMTIME_IS_NUMERIC(t) && ([entry.output hasNewPixelBufferForItemTime:t] || !entry.frame)) {
        CVPixelBufferRef pb=[entry.output copyPixelBufferForItemTime:t itemTimeForDisplay:NULL];
        if (pb) {
            CIImage *ci=[CIImage imageWithCVPixelBuffer:pb]; CGRect extent=ci.extent;
            if (extent.size.width>0 && extent.size.height>0) {
                CGFloat scale=MIN(1.0,MAX((CGFloat)cols/extent.size.width,(CGFloat)rows/extent.size.height));
                ci=[ci imageByApplyingTransform:CGAffineTransformMakeScale(scale,scale)];
                CGImageRef cg=[self.context createCGImage:ci fromRect:CGRectIntegral(ci.extent)];
                if (cg) { entry.frame=[UIImage imageWithCGImage:cg]; entry.status=@"кадры доступны"; CGImageRelease(cg); }
            }
            CVPixelBufferRelease(pb);
        }
    }
    return entry.frame;
}
- (NSData *)augment:(NSData *)sample window:(UIWindow *)window cols:(NSUInteger)cols rows:(NSUInteger)rows {
    if (!sample || !window) return sample;
    NSMutableArray<CALayer *> *stack=[NSMutableArray arrayWithObject:window.layer];
    NSMutableSet<NSValue *> *seen=[NSMutableSet new]; NSMutableData *merged=nil;
    CGFloat sx=cols/window.bounds.size.width, sy=rows/window.bounds.size.height;
    NSUInteger visited=0, players=0, composited=0, available=0;
    NSMutableOrderedSet<NSString *> *states=[NSMutableOrderedSet orderedSet];
    while (stack.count && visited++<12000 && players<8) {
        CALayer *layer=stack.lastObject; [stack removeLastObject];
        if (layer.hidden || layer.opacity<0.01) continue;
        if (layer.sublayers.count) [stack addObjectsFromArray:layer.sublayers];
        if (![layer isKindOfClass:AVPlayerLayer.class]) continue;
        AVPlayerLayer *pl=(AVPlayerLayer *)layer; AVPlayerItem *item=pl.player.currentItem;
        if (!item || CGRectIsEmpty(pl.videoRect)) continue;
        CGRect r=[pl convertRect:pl.videoRect toLayer:window.layer];
        CGRect clip=CGRectIntersection(r,window.bounds);
        for (CALayer *ancestor=pl; ancestor && ancestor!=window.layer; ancestor=ancestor.superlayer) {
            if (ancestor.masksToBounds || ancestor==pl) clip=CGRectIntersection(clip,[ancestor convertRect:ancestor.bounds toLayer:window.layer]);
        }
        if (CGRectIsNull(clip)||CGRectIsEmpty(clip)) continue;
        players++;
        NSValue *key=[NSValue valueWithNonretainedObject:item]; [seen addObject:key];
        ZRVideoEntry *e=[self entryForItem:item];
        UIImage *im=[self frameForEntry:e cols:cols rows:rows];
        if (im) available++;
        if (e.status) [states addObject:e.status];
        // If the original capture already contains video, retain that capture.
        CGRect area=CGRectIntersection(CGRectMake(clip.origin.x*sx,clip.origin.y*sy,clip.size.width*sx,clip.size.height*sy),CGRectMake(0,0,cols,rows));
        if (CGRectIsNull(area)||CGRectIsEmpty(area)) continue;
        NSUInteger x0=(NSUInteger)MAX(0,floor(CGRectGetMinX(area))), y0=(NSUInteger)MAX(0,floor(CGRectGetMinY(area)));
        NSUInteger x1=(NSUInteger)MIN(cols,ceil(CGRectGetMaxX(area))), y1=(NSUInteger)MIN(rows,ceil(CGRectGetMaxY(area)));
        if (x1<=x0 || y1<=y0) continue;
        const uint8_t *base=sample.bytes; NSUInteger dark=0,total=0;
        for (NSUInteger y=y0;y<y1;y++) for (NSUInteger x=x0;x<x1;x++) { const uint8_t *p=base+(y*cols+x)*4; total++; if (MAX(p[0],MAX(p[1],p[2]))<=20) dark++; }
        if (!total || dark*100<total*50 || !im) continue;
        CGRect dest=CGRectMake(r.origin.x*sx,r.origin.y*sy,r.size.width*sx,r.size.height*sy);
        UIGraphicsImageRenderer *rr=[[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(cols,rows) format:RasterFormat()];
        UIImage *scaled=[rr imageWithActions:^(UIGraphicsImageRendererContext *ctx) { [UIColor.blackColor setFill]; UIRectFill(CGRectMake(0,0,cols,rows)); CGContextClipToRect(ctx.CGContext,area); [im drawInRect:dest]; }];
        NSMutableData *pixels=[NSMutableData dataWithLength:cols*rows*4];
        if (!ReadRGBA(scaled.CGImage,pixels.mutableBytes,cols,rows)) continue;
        if (!merged) merged=[sample mutableCopy];
        composited++;
        uint8_t *d=merged.mutableBytes; const uint8_t *v=pixels.bytes;
        for (NSUInteger y=y0;y<y1;y++) for (NSUInteger x=x0;x<x1;x++) { NSUInteger i=(y*cols+x)*4; if (MAX(base[i],MAX(base[i+1],base[i+2]))<=20) memcpy(d+i,v+i,4); }
    }
    for (NSValue *key in [self.entries.allKeys copy]) if (![seen containsObject:key]) { [self discard:self.entries[key]]; [self.entries removeObjectForKey:key]; }
    self.diagnostic=players ? [NSString stringWithFormat:@"Плееры AVPlayerLayer: %lu\nС кадрами: %lu\nДобавлено в ASCII: %lu\n%@",(unsigned long)players,(unsigned long)available,(unsigned long)composited,[states.array componentsJoinedByString:@", "]] : @"AVPlayerLayer не обнаружен в видимой области. Возможно, используется другой видеорендерер.";
    return merged?:sample;
}
@end

// Settings are shown in a separate normal UIKit window, not in the ASCII capture.
@interface ZRSettingsView : UIViewController
@property(nonatomic) ZRSettings config;
@property(nonatomic,copy) NSString *videoDiagnostic;
@property(nonatomic,copy) NSString *probeDiagnostic;
@property(nonatomic,strong) UIImage *probePreview;
@property(nonatomic,copy) void (^probeRequested)(void);
@property(nonatomic,copy) void (^changed)(ZRSettings);
@property(nonatomic,copy) void (^closed)(void);
@property(nonatomic,strong) UIStackView *stack;
@property(nonatomic,strong) UISwitch *enabledSwitch,*colorSwitch,*inverseSwitch,*videoSwitch;
@property(nonatomic,strong) UISegmentedControl *detailControl,*fpsControl;
@property(nonatomic,strong) UISlider *brightnessSlider,*contrastSlider;
@property(nonatomic,strong) UILabel *brightnessLabel,*contrastLabel;
@end
@implementation ZRSettingsView
- (UILabel *)label:(NSString *)text {
    UILabel *label=[UILabel new]; label.text=text; label.textColor=UIColor.labelColor; label.font=[UIFont preferredFontForTextStyle:UIFontTextStyleBody]; label.numberOfLines=0; return label;
}
- (void)addSwitch:(NSString *)name control:(UISwitch *)control {
    UIStackView *row=[[UIStackView alloc] initWithArrangedSubviews:@[[self label:name],control]];
    row.axis=UILayoutConstraintAxisHorizontal; row.alignment=UIStackViewAlignmentCenter; row.spacing=12;
    [control setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [control addTarget:self action:@selector(update:) forControlEvents:UIControlEventValueChanged]; [self.stack addArrangedSubview:row];
}
- (void)addSegment:(NSString *)name control:(UISegmentedControl *)control {
    [self.stack addArrangedSubview:[self label:name]]; [self.stack addArrangedSubview:control];
    [control addTarget:self action:@selector(update:) forControlEvents:UIControlEventValueChanged];
}
- (void)viewDidLoad {
    [super viewDidLoad]; self.view.backgroundColor=UIColor.systemBackgroundColor; self.overrideUserInterfaceStyle=UIUserInterfaceStyleDark;
    UIScrollView *scroll=[UIScrollView new]; scroll.translatesAutoresizingMaskIntoConstraints=NO; [self.view addSubview:scroll];
    self.stack=[UIStackView new]; self.stack.axis=UILayoutConstraintAxisVertical; self.stack.spacing=15; self.stack.translatesAutoresizingMaskIntoConstraints=NO; [scroll addSubview:self.stack];
    UILayoutGuide *safe=self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[[scroll.topAnchor constraintEqualToAnchor:safe.topAnchor],[scroll.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor],[scroll.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor],[scroll.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor],[self.stack.topAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.topAnchor constant:20],[self.stack.bottomAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor constant:-24],[self.stack.leadingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.leadingAnchor constant:22],[self.stack.trailingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.trailingAnchor constant:-22],[self.stack.widthAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.widthAnchor constant:-44]]];
    UILabel *title=[self label:@"ASCIIOverlay"]; title.font=[UIFont monospacedSystemFontOfSize:25 weight:UIFontWeightBold];
    UIButton *done=[UIButton buttonWithType:UIButtonTypeSystem]; [done setTitle:@"Готово" forState:UIControlStateNormal]; [done addTarget:self action:@selector(done:) forControlEvents:UIControlEventTouchUpInside];
    UIStackView *header=[[UIStackView alloc] initWithArrangedSubviews:@[title,done]]; header.axis=UILayoutConstraintAxisHorizontal; header.alignment=UIStackViewAlignmentCenter; header.spacing=12; [self.stack addArrangedSubview:header];
    self.enabledSwitch=[UISwitch new]; self.colorSwitch=[UISwitch new]; self.inverseSwitch=[UISwitch new]; self.videoSwitch=[UISwitch new];
    [self addSwitch:@"ASCII-фильтр" control:self.enabledSwitch]; [self addSwitch:@"Цветной режим" control:self.colorSwitch];
    self.detailControl=[[UISegmentedControl alloc] initWithItems:@[@"Низкая",@"Средняя",@"Высокая",@"Ультра"]]; [self addSegment:@"Детализация" control:self.detailControl];
    self.fpsControl=[[UISegmentedControl alloc] initWithItems:@[@"10",@"20",@"30",@"60"]]; [self addSegment:@"Целевой FPS" control:self.fpsControl];
    self.brightnessLabel=[self label:@""]; self.brightnessSlider=[UISlider new]; self.brightnessSlider.minimumValue=0.5; self.brightnessSlider.maximumValue=1.5;
    [self.stack addArrangedSubview:self.brightnessLabel]; [self.stack addArrangedSubview:self.brightnessSlider]; [self.brightnessSlider addTarget:self action:@selector(update:) forControlEvents:UIControlEventValueChanged];
    self.contrastLabel=[self label:@""]; self.contrastSlider=[UISlider new]; self.contrastSlider.minimumValue=0.5; self.contrastSlider.maximumValue=2;
    [self.stack addArrangedSubview:self.contrastLabel]; [self.stack addArrangedSubview:self.contrastSlider]; [self.contrastSlider addTarget:self action:@selector(update:) forControlEvents:UIControlEventValueChanged];
    [self addSwitch:@"Инверсия" control:self.inverseSwitch]; [self addSwitch:@"Видео (экспериментально)" control:self.videoSwitch];
    UILabel *note=[self label:@"Три пальца открывают это меню. Видео: только доступные незашифрованные кадры AVPlayer. 60 FPS — целевое значение."]; note.textColor=UIColor.secondaryLabelColor; note.font=[UIFont preferredFontForTextStyle:UIFontTextStyleFootnote]; [self.stack addArrangedSubview:note];
    UILabel *diag=[self label:[NSString stringWithFormat:@"Диагностика видео (до открытия меню):\n%@",self.videoDiagnostic?:@"Нет данных. Включите обработку видео и откройте ролик."]];
    diag.font=[UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    [self.stack addArrangedSubview:diag];
    UILabel *probeNote=[self label:@"Тест ReplayKit: временно отключает ASCII-слой, запрашивает системное разрешение и получает несколько кадров в течение 4 секунд. Микрофон не используется. Кадры не сохраняются и не отправляются. После теста снова откройте меню тремя пальцами."];
    probeNote.font=[UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    [self.stack addArrangedSubview:probeNote];
    UIButton *probe=[UIButton buttonWithType:UIButtonTypeSystem];
    [probe setTitle:@"Тест ReplayKit (4 сек.)" forState:UIControlStateNormal];
    [probe addTarget:self action:@selector(runProbe:) forControlEvents:UIControlEventTouchUpInside];
    [self.stack addArrangedSubview:probe];
    UILabel *probeResult=[self label:self.probeDiagnostic?:@"ReplayKit: тест ещё не запускался."];
    [self.stack addArrangedSubview:probeResult];
    if (self.probePreview) {
        UIImageView *preview=[[UIImageView alloc] initWithImage:self.probePreview];
        preview.contentMode=UIViewContentModeScaleAspectFit;
        preview.backgroundColor=UIColor.blackColor;
        [self.stack addArrangedSubview:preview];
        [preview.heightAnchor constraintEqualToConstant:220].active=YES;
    }
    UIButton *reset=[UIButton buttonWithType:UIButtonTypeSystem]; [reset setTitle:@"Сбросить настройки" forState:UIControlStateNormal]; [reset addTarget:self action:@selector(reset:) forControlEvents:UIControlEventTouchUpInside]; [self.stack addArrangedSubview:reset]; [self syncControls];
}
- (void)syncControls {
    ZRSettings c=self.config; self.enabledSwitch.on=c.enabled; self.colorSwitch.on=c.colored; self.inverseSwitch.on=c.inverted; self.videoSwitch.on=c.video;
    self.detailControl.selectedSegmentIndex=c.detail; self.fpsControl.selectedSegmentIndex=c.fps==10?0:c.fps==30?2:c.fps==60?3:1;
    self.brightnessSlider.value=c.brightness; self.contrastSlider.value=c.contrast; [self updateLabels];
}
- (void)updateLabels { self.brightnessLabel.text=[NSString stringWithFormat:@"Яркость — %.0f%%",self.config.brightness*100]; self.contrastLabel.text=[NSString stringWithFormat:@"Контрастность — %.0f%%",self.config.contrast*100]; }
- (void)update:(id)sender {
    (void)sender; static const NSInteger fps[]={10,20,30,60}; ZRSettings c=self.config;
    c.enabled=self.enabledSwitch.on; c.colored=self.colorSwitch.on; c.inverted=self.inverseSwitch.on; c.video=self.videoSwitch.on; c.detail=MAX(0,MIN(3,self.detailControl.selectedSegmentIndex)); c.fps=fps[MAX(0,MIN(3,self.fpsControl.selectedSegmentIndex))]; c.brightness=self.brightnessSlider.value; c.contrast=self.contrastSlider.value;
    self.config=c; [self updateLabels]; if (self.changed) self.changed(c);
}
- (void)reset:(id)sender { (void)sender; self.config=Defaults(); [self syncControls]; if (self.changed) self.changed(self.config); }
- (void)done:(id)sender { (void)sender; if (self.closed) self.closed(); }
- (void)runProbe:(id)sender { (void)sender; if (self.probeRequested) self.probeRequested(); }
@end

// Отдельное неклавишное окно исключает повторный захват своего ASCII-слоя.
@interface ZRLiveASCIIWindow : UIWindow
@end
@implementation ZRLiveASCIIWindow
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    (void)point; (void)event; return nil;
}
@end

@interface ZRLiveASCIIController : NSObject <UIGestureRecognizerDelegate>
@property(nonatomic,strong) CADisplayLink *displayLink;
@property(nonatomic,strong) ZRLiveASCIIWindow *overlay;
@property(nonatomic,strong) UIImageView *imageView;
@property(nonatomic,weak) UIWindow *source;
@property(nonatomic) CFTimeInterval nextFrame;
@property(nonatomic) BOOL busy;
@property(nonatomic) NSUInteger generation;
@property(nonatomic,strong) dispatch_queue_t renderQueue;
@property(nonatomic) ZRSettings config;
@property(nonatomic,strong) ZRVideoSampler *videoSampler;
@property(nonatomic,strong) UIWindow *menuWindow;
@property(nonatomic,weak) UIWindow *gestureWindow;
@property(nonatomic,strong) UITapGestureRecognizer *gesture;
@property(nonatomic,strong) NSUUID *probeToken;
@property(nonatomic,copy) NSString *probeDiagnostic;
@property(nonatomic,strong) UIImage *probePreview;
@property(nonatomic,strong) CIContext *probeContext;
@property(nonatomic) NSUInteger probeFrames;
@property(nonatomic) BOOL probeStarted;
- (void)beginProbe;
- (void)finishProbe:(NSUUID *)token message:(NSString *)message;
- (void)cancelProbe;
- (void)start;
- (void)stop;
- (void)tick:(CADisplayLink *)link;
@end

@implementation ZRLiveASCIIController
- (instancetype)init {
    self = [super init];
    if (self) { _renderQueue = dispatch_queue_create("com.zrazefine.ascii.render", DISPATCH_QUEUE_SERIAL); _config=LoadSettings(); _videoSampler=[ZRVideoSampler new]; }
    return self;
}
- (UIWindow *)activeSource {
    UIApplication *app = UIApplication.sharedApplication;
    if (app.applicationState != UIApplicationStateActive) return nil;
    for (UIScene *scene in app.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class] || scene.activationState != UISceneActivationStateForegroundActive) continue;
        for (UIWindow *w in ((UIWindowScene *)scene).windows) {
            if (w!=self.menuWindow && ![w isKindOfClass:ZRLiveASCIIWindow.class] && w.isKeyWindow && !w.hidden && w.alpha>0 && w.rootViewController) return w;
        }
    }
    return nil;
}
- (void)removeOverlay {
    self.generation++;
    self.overlay.hidden = YES;
    self.overlay = nil;
    self.imageView = nil;
    self.source = nil;
}
- (void)attachGesture:(UIWindow *)window {
    if (self.gestureWindow==window && self.gesture) return;
    if (self.gesture) [self.gestureWindow removeGestureRecognizer:self.gesture];
    self.gestureWindow=window; self.gesture=nil;
    if (!window) return;
    UITapGestureRecognizer *tap=[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(openSettings:)];
    tap.numberOfTouchesRequired=3; tap.numberOfTapsRequired=1; tap.cancelsTouchesInView=NO; tap.delaysTouchesBegan=NO; tap.delaysTouchesEnded=NO; tap.delegate=self;
    [window addGestureRecognizer:tap]; self.gesture=tap;
}
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)otherGestureRecognizer { (void)gestureRecognizer; (void)otherGestureRecognizer; return YES; }
- (void)closeSettings {
    if (!self.menuWindow) return;
    UIWindow *original=self.gestureWindow; self.menuWindow.hidden=YES; self.menuWindow=nil;
    if (original && !original.hidden) [original makeKeyWindow];
    self.nextFrame=0;
}
- (void)openSettings:(UITapGestureRecognizer *)tap {
    if (tap.state!=UIGestureRecognizerStateRecognized || self.menuWindow || self.probeToken) return;
    UIWindow *window=self.gestureWindow; if (!window.windowScene) return;
    [self removeOverlay]; [self.videoSampler reset];
    UIWindow *menu=[[UIWindow alloc] initWithWindowScene:window.windowScene]; menu.frame=window.frame; menu.windowLevel=window.windowLevel+2;
    ZRSettingsView *vc=[ZRSettingsView new]; vc.config=self.config; vc.videoDiagnostic=self.config.video?self.videoSampler.diagnostic:@"Обработка видео выключена";
    __weak typeof(self) weakSelf=self;
    vc.changed=^(ZRSettings c) { ZRLiveASCIIController *owner=weakSelf; if (!owner) return; owner.config=c; SaveSettings(c); owner.displayLink.preferredFramesPerSecond=c.enabled?c.fps:10; };
    vc.closed=^{ [weakSelf closeSettings]; };
    vc.probeDiagnostic=self.probeDiagnostic;
    vc.probePreview=self.probePreview;
    vc.probeRequested=^{ [weakSelf beginProbe]; };
    menu.rootViewController=vc; self.menuWindow=menu; [menu makeKeyAndVisible];
}
- (void)beginProbe {
    if (self.probeToken) return;
    RPScreenRecorder *recorder=RPScreenRecorder.sharedRecorder;
    self.probePreview=nil;
    self.probeFrames=0;
    if (!recorder.available || recorder.recording) {
        self.probeDiagnostic=@"ReplayKit недоступен или уже используется. Остановите системную запись экрана и повторите тест.";
        [self closeSettings];
        return;
    }
    NSUUID *token=[NSUUID UUID];
    self.probeToken=token;
    self.probeStarted=NO;
    self.probeDiagnostic=@"ReplayKit: запрос разрешения…";
    self.probeContext=[CIContext contextWithOptions:@{kCIContextCacheIntermediates:@NO}];
    [self closeSettings];
    [self removeOverlay];
    [self.videoSampler reset];
    recorder.microphoneEnabled=NO;
    recorder.cameraEnabled=NO;
    __weak typeof(self) weakSelf=self;
    __block CFTimeInterval last=0;
    [recorder startCaptureWithHandler:^(CMSampleBufferRef buffer,RPSampleBufferType type,NSError *error) {
        if (error) {
            dispatch_async(dispatch_get_main_queue(),^{ [weakSelf finishProbe:token message:[NSString stringWithFormat:@"Ошибка ReplayKit: %@",error.localizedDescription]]; });
            return;
        }
        if (type!=RPSampleBufferTypeVideo || !buffer) return;
        @synchronized(token) {
            CFTimeInterval now=CACurrentMediaTime();
            if (now-last<0.7) return;
            last=now;
        }
        CVPixelBufferRef pixel=CMSampleBufferGetImageBuffer(buffer);
        if (!pixel) return;
        CVPixelBufferRetain(pixel);
        dispatch_async(dispatch_get_main_queue(),^{
            ZRLiveASCIIController *owner=weakSelf;
            if (owner && owner.probeToken==token && owner.probeStarted && UIApplication.sharedApplication.applicationState==UIApplicationStateActive) {
                CIImage *input=[CIImage imageWithCVPixelBuffer:pixel];
                CGRect rect=input.extent;
                if (rect.size.width>0 && rect.size.height>0) {
                    NSUInteger cols=MIN(100,MAX(1,(NSUInteger)round(rect.size.width/12.0)));
                    NSUInteger rows=MIN(140,MAX(1,(NSUInteger)round(cols*rect.size.height/rect.size.width*12.0/20.0)));
                    CGImageRef image=[owner.probeContext createCGImage:input fromRect:rect];
                    if (image) {
                        NSMutableData *data=[NSMutableData dataWithLength:cols*rows*4];
                        if (ReadRGBA(image,data.mutableBytes,cols,rows)) {
                            UIImage *preview=RenderASCII(data,cols,rows,owner.config);
                            if (preview) { owner.probePreview=preview; owner.probeFrames++; }
                        }
                        CGImageRelease(image);
                    }
                }
            }
            CVPixelBufferRelease(pixel);
        });
    } completionHandler:^(NSError *error) {
        dispatch_async(dispatch_get_main_queue(),^{
            ZRLiveASCIIController *owner=weakSelf;
            if (!owner || owner.probeToken!=token) {
                if (!error && recorder.recording) [recorder stopCaptureWithHandler:^(NSError *ignored){ (void)ignored; }];
                return;
            }
            if (error) { [owner finishProbe:token message:[NSString stringWithFormat:@"ReplayKit не запустился: %@",error.localizedDescription]]; return; }
            owner.probeStarted=YES;
            owner.probeDiagnostic=@"ReplayKit: тестовый захват…";
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(4*NSEC_PER_SEC)),dispatch_get_main_queue(),^{ [weakSelf finishProbe:token message:nil]; });
        });
    }];
}
- (void)finishProbe:(NSUUID *)token message:(NSString *)message {
    if (!token || self.probeToken!=token) return;
    BOOL started=self.probeStarted;
    self.probeToken=nil;
    self.probeStarted=NO;
    self.probeContext=nil;
    self.probeDiagnostic=message?:[NSString stringWithFormat:@"ReplayKit: получено %lu тестовых кадров. Проверьте, видно ли само видео на предпросмотре, а не только интерфейс.",(unsigned long)self.probeFrames];
    if (started) [RPScreenRecorder.sharedRecorder stopCaptureWithHandler:^(NSError *error){ (void)error; }];
    self.nextFrame=0;
}
- (void)cancelProbe {
    if (self.probeToken) [self finishProbe:self.probeToken message:@"Тест прерван при уходе из приложения."];
    self.probePreview=nil;
}
- (void)start {
    if (UIApplication.sharedApplication.applicationState != UIApplicationStateActive || self.displayLink) return;
    if (!PrepareGlyphs()) return;
    self.nextFrame=0;
    self.displayLink = [CADisplayLink displayLinkWithTarget:self selector:@selector(tick:)];
    self.displayLink.preferredFramesPerSecond=self.config.enabled?self.config.fps:10;
    [self.displayLink addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
}
- (void)stop {
    [self.displayLink invalidate];
    self.displayLink=nil;
    [self closeSettings]; [self attachGesture:nil]; [self.videoSampler reset];
    [self removeOverlay];
}
- (void)tick:(CADisplayLink *)link {
    if (self.menuWindow || self.probeToken) return;
    UIWindow *source=[self activeSource];
    if (!source || !source.windowScene) { if (self.overlay) [self removeOverlay]; [self attachGesture:nil]; [self.videoSampler reset]; return; }
    [self attachGesture:source];
    ZRSettings config=self.config;
    if (!config.enabled) { if (self.overlay) [self removeOverlay]; return; }
    if (self.busy || link.timestamp < self.nextFrame) return;
    self.nextFrame=link.timestamp+1.0/config.fps-0.002;
    CGSize size=source.bounds.size;
    if (size.width<1 || size.height<1) return;
    if (self.source != source || !self.overlay) {
        [self removeOverlay]; [self.videoSampler reset];
        self.source=source;
        self.overlay=[[ZRLiveASCIIWindow alloc] initWithWindowScene:source.windowScene];
        self.overlay.frame=source.frame;
        self.overlay.windowLevel=source.windowLevel+1;
        self.overlay.userInteractionEnabled=NO;
        self.overlay.accessibilityElementsHidden=YES;
        UIViewController *vc=[UIViewController new];
        vc.view.backgroundColor=UIColor.blackColor;
        vc.view.userInteractionEnabled=NO;
        self.imageView=[[UIImageView alloc] initWithFrame:vc.view.bounds];
        self.imageView.autoresizingMask=UIViewAutoresizingFlexibleWidth|UIViewAutoresizingFlexibleHeight;
        self.imageView.contentMode=UIViewContentModeScaleToFill;
        self.imageView.backgroundColor=UIColor.blackColor;
        self.imageView.userInteractionEnabled=NO;
        [vc.view addSubview:self.imageView];
        self.overlay.rootViewController=vc;
        self.overlay.hidden=YES; // показываем только после первого успешного кадра
    }
    if (!CGRectEqualToRect(self.overlay.frame, source.frame)) self.overlay.frame=source.frame;
    static const CGFloat widths[]={8.5,5.5,4.0,3.0}, heights[]={14.0,9.0,6.6,5.0};
    NSUInteger cols=MIN(180,MAX(1,(NSUInteger)round(size.width/widths[config.detail])));
    NSUInteger rows=MIN(210,MAX(1,(NSUInteger)round(size.height/heights[config.detail])));
    NSData *sample=CaptureWindow(source,cols,rows);
    if (!sample) { self.overlay.hidden=YES; return; }
    if (config.video) sample=[self.videoSampler augment:sample window:source cols:cols rows:rows];
    else [self.videoSampler reset];
    self.busy=YES;
    NSUInteger generation=self.generation;
    __weak typeof(self) weakSelf=self;
    dispatch_async(self.renderQueue, ^{
        @autoreleasepool {
            UIImage *image=RenderASCII(sample,cols,rows,config);
            dispatch_async(dispatch_get_main_queue(), ^{
                ZRLiveASCIIController *strongSelf=weakSelf;
                if (!strongSelf) return;
                strongSelf.busy=NO;
                if (generation!=strongSelf.generation || !strongSelf.overlay || !image || !CGSizeEqualToSize(strongSelf.source.bounds.size,size)) return;
                strongSelf.imageView.image=image;
                strongSelf.overlay.hidden=NO;
            });
        }
    });
}
@end

static ZRLiveASCIIController *Controller;
static void ScheduleStart(void) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(0.6*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
        [Controller start];
    });
}

%config(generator=internal);
%ctor {
    @autoreleasepool {
        dispatch_async(dispatch_get_main_queue(), ^{
            Controller=[ZRLiveASCIIController new];
            NSNotificationCenter *center=NSNotificationCenter.defaultCenter;
            [center addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note){ (void)note; ScheduleStart(); }];
            [center addObserverForName:UIApplicationWillResignActiveNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note){ (void)note; [Controller stop]; }];
            [center addObserverForName:UIApplicationDidEnterBackgroundNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note){ (void)note; [Controller cancelProbe]; }];
            [center addObserverForName:UISceneDidActivateNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note){ (void)note; ScheduleStart(); }];
            ScheduleStart();
        });
    }
}
