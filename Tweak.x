#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <CoreGraphics/CoreGraphics.h>
#import <math.h>
#import <stdint.h>
#import <string.h>

// Настройки живого фильтра. Уменьшение CellWidthPoints увеличивает детализацию.
static const CGFloat CellWidthPoints = 5.5;
static const CGFloat CellHeightPoints = 9.0;
static const NSInteger TargetFPS = 20;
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
static UIImage *RenderASCII(NSData *sample, NSUInteger cols, NSUInteger rows) {
    if (sample.length != cols*rows*4 || !GlyphsReady) return nil;
    const uint8_t *src = sample.bytes;
    const NSUInteger width = cols*GlyphWidth, height = rows*GlyphHeight;
    NSMutableData *output = [NSMutableData dataWithLength:width*height*4];
    uint8_t *dst = output.mutableBytes;
    for (NSUInteger y=0;y<rows;y++) {
        for (NSUInteger x=0;x<cols;x++) {
            const uint8_t *p = src + (y*cols+x)*4;
            const unsigned peak = MAX(p[0],MAX(p[1],p[2]));
            const unsigned luma = (54*p[0]+183*p[1]+19*p[2]) >> 8;
            // Смешение яркости с максимумом каналов помогает сохранить насыщенные цвета.
            const unsigned tone = (3*luma+2*peak)/5;
            NSUInteger index = (tone*(sizeof(Ramp)-2)+127)/255;
            const uint8_t *mask = Glyphs[index];
            for (NSUInteger gy=0;gy<GlyphHeight;gy++) {
                uint8_t *d = dst+((y*GlyphHeight+gy)*width+x*GlyphWidth)*4;
                for (NSUInteger gx=0;gx<GlyphWidth;gx++,d+=4) {
                    unsigned a = mask[gy*GlyphWidth+gx];
                    d[0]=(uint8_t)((p[0]*a+127)/255);
                    d[1]=(uint8_t)((p[1]*a+127)/255);
                    d[2]=(uint8_t)((p[2]*a+127)/255);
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

// Отдельное неклавишное окно исключает повторный захват своего ASCII-слоя.
@interface ZRLiveASCIIWindow : UIWindow
@end
@implementation ZRLiveASCIIWindow
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    (void)point; (void)event; return nil;
}
@end

@interface ZRLiveASCIIController : NSObject
@property(nonatomic,strong) CADisplayLink *displayLink;
@property(nonatomic,strong) ZRLiveASCIIWindow *overlay;
@property(nonatomic,strong) UIImageView *imageView;
@property(nonatomic,weak) UIWindow *source;
@property(nonatomic) CFTimeInterval nextFrame;
@property(nonatomic) BOOL busy;
@property(nonatomic) NSUInteger generation;
@property(nonatomic,strong) dispatch_queue_t renderQueue;
- (void)start;
- (void)stop;
- (void)tick:(CADisplayLink *)link;
@end

@implementation ZRLiveASCIIController
- (instancetype)init {
    self = [super init];
    if (self) _renderQueue = dispatch_queue_create("com.zrazefine.ascii.render", DISPATCH_QUEUE_SERIAL);
    return self;
}
- (UIWindow *)activeSource {
    UIApplication *app = UIApplication.sharedApplication;
    if (app.applicationState != UIApplicationStateActive) return nil;
    for (UIScene *scene in app.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class] || scene.activationState != UISceneActivationStateForegroundActive) continue;
        for (UIWindow *w in ((UIWindowScene *)scene).windows) {
            if (![w isKindOfClass:ZRLiveASCIIWindow.class] && w.isKeyWindow && !w.hidden && w.alpha>0 && w.rootViewController) return w;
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
- (void)start {
    if (UIApplication.sharedApplication.applicationState != UIApplicationStateActive || self.displayLink) return;
    if (!PrepareGlyphs()) return;
    self.nextFrame=0;
    self.displayLink = [CADisplayLink displayLinkWithTarget:self selector:@selector(tick:)];
    self.displayLink.preferredFramesPerSecond=TargetFPS;
    [self.displayLink addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
}
- (void)stop {
    [self.displayLink invalidate];
    self.displayLink=nil;
    [self removeOverlay];
}
- (void)tick:(CADisplayLink *)link {
    if (self.busy || link.timestamp < self.nextFrame) return;
    self.nextFrame=link.timestamp+1.0/TargetFPS-0.002;
    UIWindow *source=[self activeSource];
    if (!source || !source.windowScene) { if (self.overlay) [self removeOverlay]; return; }
    CGSize size=source.bounds.size;
    if (size.width<1 || size.height<1) return;
    if (self.source != source || !self.overlay) {
        [self removeOverlay];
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
    NSUInteger cols=MIN(160,MAX(1,(NSUInteger)round(size.width/CellWidthPoints)));
    NSUInteger rows=MIN(160,MAX(1,(NSUInteger)round(size.height/CellHeightPoints)));
    NSData *sample=CaptureWindow(source,cols,rows);
    if (!sample) { self.overlay.hidden=YES; return; }
    self.busy=YES;
    NSUInteger generation=self.generation;
    __weak typeof(self) weakSelf=self;
    dispatch_async(self.renderQueue, ^{
        @autoreleasepool {
            UIImage *image=RenderASCII(sample,cols,rows);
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
            [center addObserverForName:UISceneDidActivateNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note){ (void)note; ScheduleStart(); }];
            ScheduleStart();
        });
    }
}
